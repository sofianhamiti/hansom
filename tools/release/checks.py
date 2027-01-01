"""Wait for the release PR's CI and recover confirmed hosted-runner allocation failures."""
import subprocess
import time

from release_io import REPO, gh

REQUIRED = ("App (Swift)", "Harness (Rust)")
NO_RUNNER = "The job was not acquired by Runner of type hosted even after multiple attempts"
POLL_SECONDS = 20
START_GRACE_SECONDS = 180
WAIT_SECONDS = 2 * 60 * 60
MAX_ATTEMPTS = 3  # First attempt and two reruns, including reruns requested elsewhere.


def approved_pr(number, head):
    pr = gh(f"pulls/{number}")
    if (pr["head"]["sha"] != head or (pr["head"]["repo"] or {}).get("full_name") != REPO
            or pr["base"]["repo"]["full_name"] != REPO or pr["base"]["ref"] != "main"):
        raise RuntimeError(f"PR #{number} no longer matches the approved release head and base")
    if not pr["merged"] and (pr["state"] != "open" or pr["draft"]):
        raise RuntimeError(f"PR #{number} is closed or a draft")
    return pr


def latest_run(pr):
    head = pr["head"]
    runs = gh(f"actions/workflows/ci.yml/runs?head_sha={head['sha']}&event=pull_request&per_page=100")
    matches = [
        run for run in runs["workflow_runs"]
        if run["path"] == ".github/workflows/ci.yml" and run["event"] == "pull_request"
        and run["repository"]["full_name"] == REPO and run["head_sha"] == head["sha"]
        and (run["head_repository"] or {}).get("full_name") == REPO
        and run["head_branch"] == head["ref"]
        and any(link["number"] == pr["number"] and link["base"]["ref"] == pr["base"]["ref"]
                and link["head"]["sha"] == head["sha"] for link in run["pull_requests"])
    ]
    return max(matches, key=lambda run: run["id"], default=None)


def capacity_failure(job):
    if (job["conclusion"] not in ("cancelled", "failure") or job.get("steps") != []
            or job.get("runner_name", "unknown") not in (None, "")
            or job.get("runner_id", -1) not in (None, 0)):
        return False
    annotations = gh(f"check-runs/{job['id']}/annotations?per_page=100")
    return any(entry["annotation_level"] == "failure" and entry["message"].strip() == NO_RUNNER
               for entry in annotations)


def needs_runner(run):
    """Whether a completed run failed only because GitHub had no runner. Any other failure is final."""
    jobs = gh(f"actions/runs/{run['id']}/jobs?filter=latest&per_page=100")["jobs"]
    waiting = False
    for name in REQUIRED:
        matches = [job for job in jobs if job["name"] == name and job["head_sha"] == run["head_sha"]]
        if len(matches) != 1 or matches[0]["status"] != "completed":
            raise RuntimeError(f"CI run {run['id']} ended without one completed {name} job for this head")
        job = matches[0]
        if job["conclusion"] == "success":
            continue
        if not capacity_failure(job):
            raise RuntimeError(f"{name} ended with {job['conclusion']}. Inspect {job['html_url']}")
        waiting = True
    if not waiting and run["conclusion"] != "success":
        raise RuntimeError(f"CI workflow ended with {run['conclusion']}. Inspect {run['html_url']}")
    if waiting and run["run_attempt"] >= MAX_ATTEMPTS:
        raise RuntimeError(f"No hosted runner after {run['run_attempt']} CI attempts. Inspect {run['html_url']}")
    return waiting


def wait_for_checks(number, head):
    """Returns when the required checks passed, or when the PR was merged meanwhile, which needs them too."""
    start = time.monotonic()
    requested = None
    while time.monotonic() - start < WAIT_SECONDS:
        pr = approved_pr(number, head)
        if pr["merged"]:
            return  # GitHub no longer links its runs to it
        run = latest_run(pr)
        if run is None:
            if time.monotonic() - start >= START_GRACE_SECONDS:
                raise RuntimeError(f"CI has not registered for PR #{number} at {head}. Resume once it appears")
        elif run["status"] == "completed" and requested != (run["id"], run["run_attempt"]):
            if not needs_runner(run):
                return
            approved_pr(number, head)  # it can have moved since
            requested = run["id"], run["run_attempt"]
            try:
                gh(f"actions/runs/{run['id']}/rerun-failed-jobs", method="POST")
            except subprocess.CalledProcessError:
                # Someone else can have started it between our read and this.
                current = gh(f"actions/runs/{run['id']}")
                if (current["id"], current["run_attempt"]) == requested and current["status"] == "completed":
                    raise
            print(f"No hosted runner was free. Waiting for another (run {run['id']})", flush=True)
        time.sleep(POLL_SECONDS)
    raise TimeoutError(f"CI is still pending for PR #{number} at {head}. Resume with the same release command")
