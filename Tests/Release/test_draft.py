"""Exercise release guards with offline GitHub and git responses."""

import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class DraftTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name)
        for file in ("Scripts/version.py", "Scripts/github-release.sh", "Packaging/Info.plist", "CHANGELOG.md"):
            dest = self.work / file
            dest.parent.mkdir(exist_ok=True)
            shutil.copy(ROOT / file, dest)
        self.version = subprocess.check_output(
            ["python3", "Scripts/version.py"], cwd=self.work, text=True
        ).strip()
        self.tag = "v" + self.version
        self.out = self.work / "artifacts"
        self.out.mkdir()
        self.files = [f"keyboard-{self.version}-arm64.{suffix}" for suffix in ("dmg", "zip")]
        for name in self.files:
            (self.out / name).write_bytes(b"fixture")
        digest = hashlib.sha256(b"fixture").hexdigest()
        (self.out / "SHA256SUMS.txt").write_text("".join(f"{digest}  {n}\n" for n in self.files))
        (self.out / f"keyboard-{self.version}.md").write_text("Release notes")
        for name, code in {
            "git": "echo checkout-commit",
            "gh": r'''
echo "$*" >> "$HISTORY"
case "$*" in
  "api --paginate "*) [ "$STATE" != failure ] || exit 1; echo "$STATE";;
  *"/git/matching-refs/"*) echo "$REF";;
  *"/commits/"*) echo "$TARGET";;
  "release view "*) echo true;;
  "release create "*|"release edit "*|"release upload "*) ;;
  *) exit 9;;
esac
''',
        }.items():
            path = self.work / name
            path.write_text("#!/bin/sh\n" + code + "\n")
            path.chmod(0o700)

    def call(self, mode="draft", ok=True, **options):
        env = dict(HISTORY=str(self.work / "history"), PATH=str(self.work) + os.pathsep + os.environ["PATH"],
                   GITHUB_REPOSITORY="example/keyboard", GITHUB_OUTPUT="outputs",
                   GITHUB_REF="refs/heads/main", STATE="", REF="", TARGET="checkout-commit")
        result = subprocess.run(["bash", "Scripts/github-release.sh", mode], cwd=self.work,
                                text=True, capture_output=True, env={**env, **options})
        self.assertEqual(result.returncode == 0, ok, result.stderr)
        history = self.work / "history"
        return history.read_text() if history.exists() else ""

    def test_manual_release_targets_verified_commit_without_publishing(self):
        calls = self.call()
        self.assertIn(f"release create {self.tag} --draft", calls)
        self.assertIn("--target checkout-commit", calls)
        for name in self.files + ["SHA256SUMS.txt"]:
            self.assertIn(name, calls)

    def test_tag_and_existing_draft(self):
        ref = "refs/tags/" + self.tag
        calls = self.call(GITHUB_REF=ref, STATE="draft", REF=ref)
        self.assertIn("release edit ", calls)
        self.assertIn("release upload ", calls)
        self.assertNotIn("release create ", calls)
        self.assertNotIn("--draft=false", calls)

    def test_published_release_is_untouched(self):
        self.call("check", STATE="published")
        self.assertIn("published=true", (self.work / "outputs").read_text())
        self.assertNotIn("release ", self.call(STATE="published"))

    def test_api_failure_or_conflicting_tag_stops_the_job(self):
        self.assertNotIn("release ", self.call(STATE="failure", ok=False))
        self.assertNotIn("release ", self.call(REF="existing", TARGET="old-commit", ok=False))

    def test_bad_artifact_prevents_upload(self):
        (self.out / self.files[0]).write_bytes(b"corrupt")
        self.assertNotIn("release ", self.call(ok=False))
