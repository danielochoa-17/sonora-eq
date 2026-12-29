"""Run with: python3 -m unittest discover Tools/sonora-reviewer. Uses no network."""
import base64
import contextlib
import email.message
import io
import json
import subprocess
import tempfile
import unittest
import urllib.response
from pathlib import Path
from unittest import mock

import post_review
from post_review import ReviewError

COMMIT = "a" * 40


class ReviewBodyTests(unittest.TestCase):
    def test_names_the_reviewer_and_commit(self):
        body = post_review.review_body("Ready.\n", "Codex", COMMIT)
        self.assertIn("Automated review by Codex", body)
        self.assertIn("aaaaaaa", body)
        self.assertTrue(body.endswith("Ready.\n"))

    def test_rejects_private_or_unusable_text(self):
        cases = {
            "empty": " \n",
            "home folder": "ok\n/Users/someone/file.swift",
            "temporary folder": "/private/tmp/log.txt",
            "private key": "-----BEGIN RSA PRIVATE KEY-----",
            "GitHub token": "_ghp_" + "x" * 36 + "_",
            "signed token": "eyJhbGciOi.eyJpYXQi.c2ln",
            "email": "_someone@example.com_",
            "characters": "x" * post_review.MAXIMUM_LENGTH,
        }
        for expected, text in cases.items():
            with self.subTest(expected), self.assertRaisesRegex(ReviewError, expected):
                post_review.review_body(text, "Claude", COMMIT)

    def test_approval_needs_the_fixed_ending(self):
        ending = "No blocking findings.\n\nREADY\n"
        for text in (ending, "[minor] a.swift:1 — No changes needed.\n" + ending):
            self.assertIn("It approves this commit",
                          post_review.review_body(text, "Codex", COMMIT, approves=True))
        refused = (
            "READY", "Looks good", "NEEDS CHANGES", ending + "not yet",
            "[blocking] a.swift:1\n" + ending,
            "Ready to merge? No.\n[blocking] a.swift:1\n" + ending,
            "__Blocking findings__\n" + ending,
            "NOT\n**READY**\n" + ending,
            "REQUEST\n**CHANGES**\n" + ending,
        )
        for text in refused:
            with self.subTest(text), self.assertRaisesRegex(ReviewError, "approve"):
                post_review.review_body(text, "Codex", COMMIT, approves=True)
            self.assertIn("not an approval", post_review.review_body(text, "Codex", COMMIT))

    def test_reports_the_line_of_private_text(self):
        with self.assertRaisesRegex(ReviewError, "line 2 "):
            post_review.review_body("ok\n/Users/someone/file", "Claude", COMMIT)


class CredentialTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.folder = Path(temporary.name)
        self.key = self.folder / "private-key.pem"
        subprocess.run(["/usr/bin/openssl", "genrsa", "-out", str(self.key), "2048"],
                       check=True, capture_output=True)
        self.key.chmod(0o600)
        (self.folder / "app-id").write_text("12345\n")

    def test_reads_valid_credentials(self):
        self.assertEqual(post_review.read_credentials(self.folder), ("12345", self.key))

    def test_rejects_a_key_that_others_can_read(self):
        self.key.chmod(0o644)
        with self.assertRaisesRegex(ReviewError, "chmod 600"):
            post_review.read_credentials(self.folder)

    def test_rejects_missing_files(self):
        self.key.unlink()
        with self.assertRaisesRegex(ReviewError, "does not exist"):
            post_review.read_credentials(self.folder)

    def test_token_has_a_valid_signature_and_short_life(self):
        content, _, signature = post_review.app_token("12345", self.key, 1_000).rpartition(".")
        decode = lambda text: base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))
        self.assertEqual(json.loads(decode(content.split(".")[1])),
                         {"iat": 940, "exp": 1_540, "iss": "12345"})
        public, signed = self.folder / "public.pem", self.folder / "signature"
        subprocess.run(["/usr/bin/openssl", "rsa", "-in", str(self.key), "-pubout", "-out", str(public)],
                       check=True, capture_output=True)
        signed.write_bytes(decode(signature))
        subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-verify", str(public),
                        "-signature", str(signed)],
                       input=content.encode(), check=True, capture_output=True)


class PublishTests(unittest.TestCase):
    def publish(self, state="open", head=COMMIT, base="main", approves=False):
        self.calls = []
        answers = {
            "installation": {"id": 7},
            "access_tokens": {"token": "limited"},
            "3": {"state": state, "head": {"sha": head},
                  "base": {"ref": base, "repo": {"full_name": "danielochoa-17/sonora-eq"}}},
            "reviews": {"html_url": "https://example.com/review"},
        }

        def call(method, path, token, payload=None):
            self.calls.append((method, path, token, payload))
            return answers[path.rsplit("/", 1)[1]]

        return post_review.publish(3, COMMIT, "text", "app", approves, call)

    def test_posts_a_comment_with_a_limited_token(self):
        self.assertEqual(self.publish(), "https://example.com/review")
        self.assertEqual(self.calls[1][3], {
            "repositories": ["sonora-eq"], "permissions": {"pull_requests": "write"},
        })
        method, path, token, payload = self.calls[-1]
        self.assertEqual((method, path, token),
                         ("POST", "/repos/danielochoa-17/sonora-eq/pulls/3/reviews", "limited"))
        self.assertEqual(payload, {"commit_id": COMMIT, "body": "text", "event": "COMMENT"})

    def test_approves_only_when_asked(self):
        self.publish(approves=True)
        self.assertEqual(self.calls[-1][3]["event"], "APPROVE")

    def test_refuses_unexpected_pull_requests(self):
        for options, message in (({"state": "closed"}, "not open"),
                                 ({"base": "other"}, "does not target main"),
                                 ({"head": "b" * 40}, "Review it again")):
            with self.subTest(message), self.assertRaisesRegex(ReviewError, message):
                self.publish(**options)
            self.assertFalse(any(path.endswith("/reviews") for _, path, _, _ in self.calls))


class RedirectTests(unittest.TestCase):
    def test_does_not_follow_redirects_with_the_token(self):
        headers = email.message.Message()
        headers["Location"] = "https://example.com/stolen"
        response = urllib.response.addinfourl(io.BytesIO(), headers, post_review.API, 302)
        response.msg = "Found"
        with mock.patch("urllib.request.HTTPSHandler.https_open", return_value=response) as send:
            with self.assertRaisesRegex(ReviewError, "302"):
                post_review.call_github("GET", "/first", "token")
        self.assertEqual(send.call_count, 1)


class ArgumentTests(unittest.TestCase):
    def test_rejects_abbreviated_options(self):
        for option in ("--p", "--a"):
            with self.subTest(option), contextlib.redirect_stderr(io.StringIO()) as output:
                with self.assertRaises(SystemExit):
                    post_review.main(["3", "a.md", "--commit", COMMIT, "--reviewer", "Codex", option])
                self.assertIn("unrecognized arguments", output.getvalue())


if __name__ == "__main__":
    unittest.main()
