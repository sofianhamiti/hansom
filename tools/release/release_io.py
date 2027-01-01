"""Shared release inputs and the GitHub REST client."""
import hashlib
import json
from pathlib import Path
import subprocess
from urllib.parse import urlsplit

REPO = "sofianhamiti/hansom"
INPUT_NAMES = ("Hansom.dmg", "appcast.xml", "release-notes.md")


def file_sha256(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def split_s3(uri):
    parsed = urlsplit(uri)
    if (parsed.scheme != "s3" or not parsed.netloc or parsed.username or parsed.password
            or ":" in parsed.netloc or parsed.query or parsed.fragment):
        raise ValueError("Expected s3://bucket/prefix")
    key = parsed.path.lstrip("/").rstrip("/")
    if any(part in (".", "..", "") for part in key.split("/")) and key:
        raise ValueError("Invalid S3 key segment")
    return parsed.netloc, key


def gh(path, *, method="GET", fields=None):
    command = ["gh", "api", "--method", method, f"repos/{REPO}/{path}"]
    if fields is not None:
        command.extend(["--input", "-"])
    result = subprocess.run(command, input=json.dumps(fields) if fields is not None else None,
                            capture_output=True, text=True, check=True)
    return json.loads(result.stdout) if result.stdout.strip() else None
