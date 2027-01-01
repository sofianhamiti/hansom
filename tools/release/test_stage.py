import base64
import contextlib
import hashlib
import io
import json
import shlex
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import stage


class StageTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.package = self.root / "package"
        self.notes = self.root / "release notes.md"
        self.notes.write_text("Changes in this release.\n")
        self.assets = self.package / "assets"
        self.assets.mkdir(parents=True)
        self.evidence = self.package / "evidence"
        self.evidence.mkdir()
        self.git("init", "-q")
        (self.root / "source").write_text("build input")
        self.git("add", "source")
        self.tree = self.git("write-tree")
        (self.root / "README.md").write_text("new release")
        (self.root / "app/Tests").mkdir(parents=True)
        (self.root / "app/Tests/BarTests.swift").write_text("a fixed test")
        (self.root / "CHANGELOG.md").write_text("# Changelog\n\n## [1.2.30](https://example.org) - 2027-01-03\n\n- Later.\n\n"
                                                "## [1.2.3](https://example.org) - 2027-01-02\n\n- **Ours.** Café.\n\n### More\n\n- Also ours.\n\n"
                                                "## 1.2.2 - 2027-01-01\n\n- Before 1.2.3.\n\n## 1.2.1\n\n## 1.0.0\n\n- One.\n\n## 1.0.0\n\n- Two.\n", encoding="utf-8")
        self.git("add", "README.md", "CHANGELOG.md", "app/Tests")
        self.head = self.git("commit-tree", self.git("write-tree"), "-m", "release")
        root_patch = patch.object(stage, "REPO_ROOT", self.root)
        root_patch.start()
        self.addCleanup(root_patch.stop)

        (self.assets / "Hansom.dmg").write_bytes(b"fixture")
        self.feed = self.assets / "appcast.xml"
        self.feed.write_text(f'''<rss xmlns:sparkle="{stage.SPARKLE[1:-1]}"><channel><item>
<sparkle:version>1.2.3</sparkle:version><sparkle:shortVersionString>1.2.3</sparkle:shortVersionString>
<enclosure url="https://github.com/{stage.REPO}/releases/download/v1.2.3/Hansom.dmg"
length="7" sparkle:edSignature="fixture-signature"/></item></channel></rss>''')
        self.build_receipt()
        self.upgrade = {"start": "1.0.0", "end": "1.2.3", "signature_ok": True, "staple_ok": True,
                        "gatekeeper_ok": True, "installer_sha256": stage.file_sha256(self.assets / "Hansom.dmg")}
        (self.evidence / "upgrade.json").write_text(json.dumps(self.upgrade))

    def git(self, *args):
        return subprocess.check_output(
            ["git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.org",
             "-c", "commit.gpgsign=false", *args], cwd=self.root, text=True,
        ).strip()

    def build_receipt(self):
        assets = {p.name: {"sha256": stage.file_sha256(p), "bytes": p.stat().st_size} for p in self.assets.iterdir()}
        (self.evidence / "artifacts.json").write_text(json.dumps(
            {"version": "1.2.3", "productTree": self.tree, "assets": assets}))

    def prepare(self):
        return stage.prepare(self.package, self.notes, "1.2.3", 8, self.head)

    def test_stages_manifest_last_and_prints_reproducible_handoff(self):
        prefix = "s3://example-bucket/approval copy"
        argv = ["stage.py", "--s3", prefix, "--version", "1.2.3", "--pr", "8", "--head", self.head.upper(),
                "--package", str(self.package), "--notes", str(self.notes)]
        uploads = {}

        def put(bucket, key, path, receipt):
            data = path.read_bytes()
            self.assertEqual(receipt, {"sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)})
            self.assertEqual(bucket, "example-bucket")
            self.assertTrue(key.startswith(f"approval copy/1.2.3/{self.head}/"))
            uploads[key.rsplit("/", 1)[1]] = data

        with patch("sys.argv", argv), patch.object(stage, "put_immutable", side_effect=put):
            outputs = []
            for _ in range(2):
                with contextlib.redirect_stdout(io.StringIO()) as output:
                    stage.main()
                outputs.append(output.getvalue())
        self.assertEqual(list(uploads), [*stage.INPUT_NAMES, "manifest.json"])
        self.assertEqual(outputs[0], outputs[1])
        self.assertEqual(shlex.split(outputs[0]), ["python3", "tools/release/publish.py",
                         f"{prefix}/1.2.3/{self.head}/manifest.json", hashlib.sha256(uploads["manifest.json"]).hexdigest()])
        self.assertEqual(json.loads(uploads["manifest.json"]), self.prepare()[1])

    def test_notes_are_the_section_of_the_version_unless_given(self):
        ours = "- **Ours.** Café.\n\n### More\n\n- Also ours.\n"
        self.assertEqual(stage.changelog_notes(self.head, "1.2.3"), ours)
        self.assertEqual(stage.changelog_notes(self.head, "1.2.2"), "- Before 1.2.3.\n")
        for version in ("1.2", "9.9.9", "1.2.1", "1.0.0"):  # part of a number, none, empty, twice
            with self.subTest(version=version), self.assertRaisesRegex(ValueError, "one section"):
                stage.changelog_notes(self.head, version)

        (self.root / "CHANGELOG.md").write_text("## 1.2.3\n\n- Not approved.\n")  # only what is in the approved commit counts
        argv = ["stage.py", "--s3", "s3://example-bucket/p", "--version", "1.2.3", "--pr", "8", "--head", self.head, "--package", str(self.package)]
        for extra, expect in [([], ours), (["--notes", str(self.notes)], "Changes in this release.\n")]:
            staged = {}
            with self.subTest(extra=extra), patch("sys.argv", argv + extra), contextlib.redirect_stdout(io.StringIO()), \
                    patch.object(stage, "put_immutable", side_effect=lambda _, key, path, record: staged.update({key.rsplit("/", 1)[1]: path.read_bytes()})):
                stage.main()
                self.assertEqual(staged["release-notes.md"].decode("utf-8"), expect)
                self.assertEqual(json.loads(staged["manifest.json"])["files"]["release-notes.md"]["sha256"], hashlib.sha256(expect.encode("utf-8")).hexdigest())

    def test_rejects_source_change(self):
        (self.root / "source").write_text("different build input")
        self.git("add", "source")
        self.head = self.git("commit-tree", self.git("write-tree"), "-m", "changed source")
        with self.assertRaisesRegex(ValueError, "built source"):
            self.prepare()

    def test_rejects_changed_dmg_and_stale_or_failed_upgrade(self):
        dmg = self.assets / "Hansom.dmg"
        dmg.write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "build receipt"):
            self.prepare()
        self.build_receipt()
        with self.assertRaisesRegex(ValueError, "upgrade.json"):
            self.prepare()
        self.upgrade.update(installer_sha256=stage.file_sha256(dmg), signature_ok=False)
        (self.evidence / "upgrade.json").write_text(json.dumps(self.upgrade))
        with self.assertRaisesRegex(ValueError, "upgrade.json"):
            self.prepare()

    def test_rejects_wrong_sparkle_target_or_length_even_with_matching_hash(self):
        initial = self.feed.read_text()
        for original, wrong in [("download/v1.2.3", "download/latest"), ('length="7"', 'length="8"'),
                                ("1.2.3</sparkle:version>", "1.2.2</sparkle:version>")]:
            with self.subTest(wrong=wrong):
                self.feed.write_text(initial.replace(original, wrong))
                self.build_receipt()
                with self.assertRaisesRegex(ValueError, "appcast.xml"):
                    self.prepare()


class ImmutableObjectTest(unittest.TestCase):
    def test_conditional_writes_and_existing_object_comparison(self):
        record = {"sha256": hashlib.sha256(b"staged").hexdigest(), "bytes": 6}
        checksum = base64.b64encode(bytes.fromhex(record["sha256"])).decode()
        metadata = {"ChecksumSHA256": checksum, "ContentLength": 6}
        created = subprocess.CompletedProcess([], 0, "", "")
        exists = subprocess.CompletedProcess([], 1, "", "An error occurred (PreconditionFailed)")
        conflict = subprocess.CompletedProcess([], 1, "", "An error occurred (ConditionalRequestConflict)")
        for responses in ([created], [exists], [conflict, exists]):
            with self.subTest(responses=responses), patch.object(stage.subprocess, "run", side_effect=responses) as put, \
                    patch.object(stage.subprocess, "check_output", return_value=json.dumps(metadata)) as head:
                stage.put_immutable("bucket", "key", Path("fixture"), record)
                cmd = put.call_args.args[0]
                self.assertEqual(cmd[cmd.index("--if-none-match") + 1], "*")
                self.assertEqual(cmd[cmd.index("--checksum-sha256") + 1], checksum)
                self.assertIn("--checksum-mode", head.call_args.args[0])
        for wrong in ({"ChecksumSHA256": "other"}, {"ContentLength": 7}):
            with self.subTest(wrong=wrong), patch.object(stage.subprocess, "run", return_value=exists), \
                    patch.object(stage.subprocess, "check_output", return_value=json.dumps({**metadata, **wrong})):
                with self.assertRaisesRegex(ValueError, "different checksum or size"):
                    stage.put_immutable("bucket", "key", Path("fixture"), record)
        denied = subprocess.CompletedProcess([], 1, "", "An error occurred (AccessDenied)")
        with patch.object(stage.subprocess, "run", return_value=denied), \
                patch.object(stage.subprocess, "check_output") as head:
            with self.assertRaisesRegex(ValueError, "AccessDenied"):
                stage.put_immutable("bucket", "key", Path("fixture"), record)
            head.assert_not_called()


if __name__ == "__main__":
    unittest.main()
