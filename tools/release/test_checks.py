import copy
import subprocess
import unittest
from unittest.mock import patch

import checks

HEAD = "a" * 40
REPO = {"full_name": checks.REPO}
PR = {"number": 6, "state": "open", "merged": False, "draft": False, "head": {"ref": "release", "sha": HEAD, "repo": REPO},
      "base": {"ref": "main", "repo": REPO}}
RUN = {"id": 301, "repository": REPO, "head_repository": REPO, "head_sha": HEAD, "head_branch": "release",
       "path": ".github/workflows/ci.yml", "event": "pull_request", "run_attempt": 1, "status": "completed",
       "conclusion": "cancelled", "pull_requests": [{"number": 6, "head": {"sha": HEAD}, "base": {"ref": "main"}}],
       "html_url": "https://github.com/example/run"}


def job(name, job_id, conclusion, attempt=1):
    acquired = conclusion == "success"
    return {"name": name, "id": job_id, "run_id": RUN["id"], "head_sha": HEAD, "run_attempt": attempt,
            "status": "completed", "conclusion": conclusion, "steps": [{"conclusion": "success"}] if acquired else [],
            "runner_name": "GitHub Actions" if acquired else "", "runner_id": 123 if acquired else 0,
            "html_url": f"https://github.com/example/{job_id}"}


class ReleaseChecks(unittest.TestCase):
    def setUp(self):
        self.pr = copy.deepcopy(PR)
        self.run = copy.deepcopy(RUN)
        self.jobs = [job("App (Swift)", 201, "cancelled"), job("Harness (Rust)", 202, "success")]
        self.annotations = [{"annotation_level": "failure", "message": checks.NO_RUNNER}]
        self.runs = [self.run]
        self.posts = []
        self.after_post = lambda: None
        self.after_jobs = lambda: None
        self.seconds = 0
        patches = [patch.object(checks, "gh", side_effect=self.api),
                   patch.object(checks.time, "monotonic", side_effect=lambda: self.seconds),
                   patch.object(checks.time, "sleep", side_effect=self.sleep)]
        for mock in patches:
            mock.start()
            self.addCleanup(mock.stop)

    def api(self, path, *, method="GET"):
        if method == "POST":
            self.posts.append(path)
            return self.after_post()
        if path == "pulls/6":
            return copy.deepcopy(self.pr)
        if path == f"actions/workflows/ci.yml/runs?head_sha={HEAD}&event=pull_request&per_page=100":
            return {"workflow_runs": copy.deepcopy(self.runs)}
        if path == "actions/runs/301/jobs?filter=latest&per_page=100":
            self.after_jobs()
            return {"jobs": self.jobs}
        if path.startswith("check-runs/") and path.endswith("/annotations?per_page=100"):
            return self.annotations
        if path == "actions/runs/301":
            return self.run
        self.fail(f"Unexpected API call {method} {path}")

    def sleep(self, seconds):
        self.seconds += seconds

    def wait(self):
        checks.wait_for_checks(6, HEAD)

    def success(self):
        self.run.update(run_attempt=2, status="completed", conclusion="success")
        # GitHub's latest jobs can retain the successful sibling from attempt 1.
        self.jobs[0] = job("App (Swift)", 205, "success", attempt=2)

    def test_delayed_registration_and_rerun(self):
        self.runs.clear()

        def advance(seconds):
            self.seconds += seconds
            if not self.runs:
                self.runs.append(self.run)
            if len(self.posts) == 1 and self.seconds >= 3 * checks.POLL_SECONDS:
                self.success()
        with patch.object(checks.time, "sleep", side_effect=advance):
            self.wait()
        self.assertEqual(self.posts, ["actions/runs/301/rerun-failed-jobs"])

    def test_hint_without_failure_or_any_runner_activity_is_final(self):
        for change, annotation in [
                ({}, {"annotation_level": "notice", "message": "Due to capacity constraints, jobs may wait"}),
                ({"steps": [{"conclusion": "failure"}]}, self.annotations[0]),
                ({"runner_id": 123}, self.annotations[0]), ({"runner_name": "runner"}, self.annotations[0]),
                ({"steps": None}, self.annotations[0])]:
            with self.subTest(change=change, annotation=annotation):
                self.jobs[0] = dict(job("App (Swift)", 201, "cancelled"), **change)
                self.annotations = [annotation]
                with self.assertRaisesRegex(RuntimeError, "Inspect"):
                    self.wait()
        self.assertEqual(self.posts, [])

    def test_both_without_a_runner_take_one_rerun(self):
        self.jobs[1] = job("Harness (Rust)", 202, "cancelled")

        def both():
            self.success()
            self.jobs[1] = job("Harness (Rust)", 206, "success", attempt=2)
        self.after_post = both
        self.wait()
        self.assertEqual(self.posts, ["actions/runs/301/rerun-failed-jobs"])

    def test_merged_elsewhere_while_waiting(self):
        self.run.update(status="in_progress")

        def merged(seconds):
            self.seconds += seconds
            self.pr.update(merged=True, state="closed")
            self.run["pull_requests"] = []  # as GitHub does
        with patch.object(checks.time, "sleep", side_effect=merged):
            self.wait()
        self.assertEqual(self.posts, [])

    def test_real_failure_in_sibling_prevents_any_retry(self):
        self.jobs[1].update(conclusion="failure")
        with self.assertRaisesRegex(RuntimeError, "Harness.*failure"):
            self.wait()
        self.assertEqual(self.posts, [])

    def test_preexisting_attempts_count_toward_ceiling(self):
        self.run["run_attempt"] = 2

        def fail_to_allocate():
            self.run["run_attempt"] = 3
            self.jobs[0] = job("App (Swift)", 204, "failure", attempt=3)
        self.after_post = fail_to_allocate
        for _ in range(2):  # A process restart must not reset the limit.
            with self.assertRaisesRegex(RuntimeError, "3 CI attempts"):
                self.wait()
        self.assertEqual(self.posts, ["actions/runs/301/rerun-failed-jobs"])

    def test_workflow_event_sha_fork_and_pr_must_match(self):
        for change in ({"head_sha": "b" * 40}, {"head_repository": {"full_name": "someone/hansom"}},
                       {"repository": {"full_name": "someone/hansom"}}, {"event": "push"},
                       {"path": ".github/workflows/another.yml"}, {"head_branch": "other"},
                       {"pull_requests": []}, {"pull_requests": [{"number": 9}]}):
            with self.subTest(change=change):
                self.runs = [dict(self.run, **change)]
                with self.assertRaisesRegex(RuntimeError, "not registered"):
                    self.wait()
        self.assertEqual(self.posts, [])

    def test_newer_run_takes_precedence(self):
        self.runs.append(dict(self.run, id=302, status="in_progress"))
        with patch.object(checks, "WAIT_SECONDS", checks.POLL_SECONDS):
            with self.assertRaisesRegex(TimeoutError, "Resume"):
                self.wait()
        self.assertEqual(self.posts, [])

    def test_moved_head_between_read_and_retry_is_refused(self):
        self.after_jobs = lambda: self.pr["head"].update(sha="b" * 40)
        with self.assertRaisesRegex(RuntimeError, "no longer matches"):
            self.wait()
        self.assertEqual(self.posts, [])

    def test_concurrent_rerun(self):
        def conflict():
            self.success()
            raise subprocess.CalledProcessError(1, "gh")
        self.after_post = conflict
        self.wait()
        self.assertEqual(self.posts, ["actions/runs/301/rerun-failed-jobs"])

    def test_auth_failure_is_reported(self):
        def unauthorized():
            raise subprocess.CalledProcessError(1, "gh")
        self.after_post = unauthorized
        with self.assertRaises(subprocess.CalledProcessError):
            self.wait()


if __name__ == "__main__":
    unittest.main()
