#!/usr/bin/env python3
"""Posts a finished review on a Sonora EQ pull request as the sonora-reviewer GitHub App.

It only prints the review unless --publish is given, and only comments unless --approve is given.
It never edits, merges or pushes.
"""
import argparse
import base64
import json
import re
import stat
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

OWNER = "danielochoa-17"
REPOSITORY = "sonora-eq"
BASE_BRANCH = "main"
API = "https://api.github.com"
CONFIG = Path.home() / ".config/sonora-reviewer"
MAXIMUM_LENGTH = 65_000  # GitHub accepts 65,536 characters.
PRIVATE_TEXT = {
    "a home folder path": re.compile(r"/Users/[^/\s]+|/home/[^/\s]+"),
    "a temporary folder path": re.compile(r"/private/(?:tmp|var)/"),
    "a private key": re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"),
    "a GitHub token": re.compile(r"(?:gh[a-z]_|github_pat_)\w{16,}"),
    "a signed token": re.compile(r"eyJ[\w-]+\.[\w-]+\.[\w-]+"),
    "an email address": re.compile(r"[\w.+-]{1,64}@[\w-]+\.[a-z]{2,}", re.IGNORECASE),
}


# An approval must end with these lines. Prose cannot be understood reliably, so the format is fixed.
APPROVAL_ENDING = ["No blocking findings.", "READY"]
# A safety net for contradictions. It has no exceptions, so a doubtful review is refused.
CONTRADICTION = re.compile(r"\b(?:not ready|needs? changes|request(?:s|ed|ing)? changes)\b")


class ReviewError(Exception):
    """A problem that the operator can fix."""


def review_body(text, reviewer, commit, approves=False):
    """Returns the text to publish.

    Raises ReviewError if it is empty, too long or private, or if it approves a change that the
    review itself says is not ready.
    """
    if not text.strip():
        raise ReviewError("the review is empty")
    if approves:
        lines = [line.strip() for line in text.splitlines() if line.strip()]
        if lines[-2:] != APPROVAL_ENDING:
            raise ReviewError(f"to approve, the last lines must be: {' / '.join(APPROVAL_ENDING)}")
        words = re.sub(r"[\W_]+", " ", text.lower())
        if words.count("blocking") != 1 or CONTRADICTION.search(words):
            raise ReviewError("the review contradicts its verdict, so it cannot approve")
    for name, pattern in PRIVATE_TEXT.items():
        match = pattern.search(text)
        if match:
            line = text.count("\n", 0, match.start()) + 1
            raise ReviewError(f"line {line} contains {name}. Remove it before publishing")
    meaning = "It approves this commit" if approves else "It is not an approval"
    body = (
        f"**Automated review by {reviewer}** of commit {commit[:7]}, posted at the project "
        f"owner's request. {meaning}.\n\n{text.strip()}\n"
    )
    if len(body) > MAXIMUM_LENGTH:
        raise ReviewError(f"the review has {len(body)} characters. The limit is {MAXIMUM_LENGTH}")
    return body


def read_credentials(folder):
    """Returns the app ID and the key path. The key must be readable only by its owner."""
    identifier, key = folder / "app-id", folder / "private-key.pem"
    for path in (identifier, key):
        if not path.is_file():
            raise ReviewError(f"{path} does not exist. See Tools/sonora-reviewer/README.md")
    if stat.S_IMODE(key.stat().st_mode) & 0o077:
        raise ReviewError(f"other users can read {key}. Run: chmod 600 {key}")
    app_id = identifier.read_text().strip()
    if not re.fullmatch(r"\w+", app_id):
        raise ReviewError(f"{identifier} must contain only the app ID")
    return app_id, key


def app_token(app_id, key, now):
    """Returns a signed token that identifies the app for nine minutes."""
    def encode(data):
        return base64.urlsafe_b64encode(data).rstrip(b"=")

    # GitHub recommends an earlier start, in case the clocks differ.
    claims = {"iat": now - 60, "exp": now + 540, "iss": app_id}
    content = b".".join(
        encode(json.dumps(part).encode()) for part in ({"alg": "RS256", "typ": "JWT"}, claims)
    )
    signed = subprocess.run(
        ["/usr/bin/openssl", "dgst", "-sha256", "-sign", str(key)],
        input=content, capture_output=True,
    )
    if signed.returncode != 0:
        raise ReviewError(f"{key} is not a valid private key")
    return (content + b"." + encode(signed.stdout)).decode()


class RefuseRedirects(urllib.request.HTTPRedirectHandler):
    """Python would send the token to the new address, even on another host."""

    def redirect_request(self, *_):
        return None


def call_github(method, path, token, payload=None):
    request = urllib.request.Request(
        API + path, method=method,
        data=None if payload is None else json.dumps(payload).encode(),
        headers={
            "Accept": "application/vnd.github+json",
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
            "User-Agent": "sonora-reviewer",
            "X-GitHub-Api-Version": "2022-11-28",
        },
    )
    try:
        opener = urllib.request.build_opener(RefuseRedirects)
        with opener.open(request, timeout=30) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        detail = error.read().decode(errors="replace")[:300]
        raise ReviewError(f"GitHub refused {method} {path}: {error.code} {detail}") from error
    except urllib.error.URLError as error:
        raise ReviewError(f"GitHub could not be reached: {error.reason}") from error


def publish(number, commit, body, token, approves=False, call=call_github):
    """Posts the review and returns its URL. `token` identifies the app."""
    repository = f"/repos/{OWNER}/{REPOSITORY}"
    installation = call("GET", f"{repository}/installation", token)
    # The token is limited to this repository, even if the app is installed on others.
    access = call(
        "POST", f"/app/installations/{installation['id']}/access_tokens", token,
        {"repositories": [REPOSITORY], "permissions": {"pull_requests": "write"}},
    )["token"]
    pull = call("GET", f"{repository}/pulls/{number}", access)
    if pull["state"] != "open":
        raise ReviewError(f"pull request {number} is not open")
    base = pull["base"]
    if (base["repo"]["full_name"], base["ref"]) != (f"{OWNER}/{REPOSITORY}", BASE_BRANCH):
        raise ReviewError(f"pull request {number} does not target {BASE_BRANCH}")
    if pull["head"]["sha"] != commit:
        raise ReviewError(
            f"pull request {number} is now at {pull['head']['sha'][:7]}, but the review is of "
            f"{commit[:7]}. Review it again"
        )
    review = call(
        "POST", f"{repository}/pulls/{number}/reviews", access,
        {"commit_id": commit, "body": body, "event": "APPROVE" if approves else "COMMENT"},
    )
    return review["html_url"]


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("number", type=int, help="pull request number")
    parser.add_argument("review", type=Path, help="Markdown file with the review")
    parser.add_argument("--commit", required=True, help="full SHA of the reviewed commit")
    parser.add_argument("--reviewer", required=True, choices=["Claude", "Codex"])
    parser.add_argument("--approve", action="store_true", help="approve instead of only commenting")
    parser.add_argument("--publish", action="store_true", help="post it. Without this, only print it")
    options = parser.parse_args(arguments)
    try:
        if not re.fullmatch(r"[0-9a-f]{40}", options.commit):
            raise ReviewError("--commit needs the full 40-character SHA")
        body = review_body(
            options.review.read_text(), options.reviewer, options.commit, options.approve
        )
        if not options.publish:
            print(body)
            print(f"Not published. Target: {OWNER}/{REPOSITORY}, pull request {options.number}.",
                  file=sys.stderr)
            return 0
        app_id, key = read_credentials(CONFIG)
        token = app_token(app_id, key, int(time.time()))
        print(publish(options.number, options.commit, body, token, options.approve))
        return 0
    except (ReviewError, OSError, UnicodeDecodeError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
