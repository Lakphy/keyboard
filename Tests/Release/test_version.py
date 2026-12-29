"""Exercise the standalone release CLI without changing repository metadata."""

from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / "Scripts" / "version.py"
VERSION = "1.20.0"
HEADER = f"## [{VERSION}] - 2024-02-29"
BODY = "### 新增\n\n- 保留 **Markdown** 与中文。\n- 支持多行。\n"
LOG = f"# 更新日志\n\n## [Unreleased]\n\n待发布\n\n{HEADER}\n\n{BODY}\n## [1.2.0] - 2023-01-02\n\n旧版\n"
INFO = {
    "CFBundleShortVersionString": VERSION,
    "CFBundleVersion": "21",
    "CFBundleIdentifier": "org.lakphy.inputmethod.keyboard",
    "LSMinimumSystemVersion": "27.0",
}


class VersionTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.cli = self.root / "Scripts" / "version.py"
        self.cli.parent.mkdir()
        shutil.copyfile(SCRIPT, self.cli)
        self.plist = self.root / "Packaging" / "Info.plist"
        self.plist.parent.mkdir()
        self.plist.write_bytes(plistlib.dumps(INFO))
        self.log = self.root / "CHANGELOG.md"
        self.log.write_text(LOG, encoding="utf-8")

    def invoke(self, *args, success=True):
        # Use another working directory to check root discovery and relative outputs.
        result = subprocess.run([sys.executable, "-B", str(self.cli), *args], cwd=self.cli.parent,
                                capture_output=True, encoding="utf-8")
        if success:
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stderr, "")
            if "--help" not in args:
                self.assertEqual(result.stdout, VERSION + "\n")
        else:
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")
            self.assertTrue(result.stderr)
            self.assertNotIn("Traceback", result.stderr)
        return result

    def test_default_and_help(self):
        self.invoke()
        self.log.unlink()
        self.plist.unlink()
        help_text = self.invoke("--help").stdout
        for flag in ("--tag", "--github-output", "--notes"):
            self.assertIn(flag, help_text)
        self.invoke(success=False)

    def test_outputs_and_valid_tag(self):
        self.plist.write_bytes(plistlib.dumps(INFO, fmt=plistlib.FMT_BINARY))
        self.log.write_bytes(LOG.replace("\n", "\r\n").encode("utf-8-sig"))
        output = self.root / "github"
        output.write_bytes(b"other=keep")
        notes = self.cli.parent / "notes.md"
        notes.write_bytes(b"replace me")
        self.invoke("--tag", "v" + VERSION, "--github-output", str(output), "--notes", notes.name)
        self.assertEqual(notes.read_text(encoding="utf-8"), BODY)
        self.invoke("--github-output", str(output))
        lines = f"version={VERSION}\ntag=v{VERSION}\n" * 2
        self.assertEqual(output.read_bytes(), ("other=keep\n" + lines).encode())

    def test_markdown_samples_are_not_headings(self):
        body = BODY + "\n~~~md\n" + HEADER + "\n~~~\n"
        self.log.write_text(HEADER + "\n" + body, encoding="utf-8")
        notes = self.root / "sample.md"
        self.invoke("--notes", str(notes))
        self.assertEqual(notes.read_text(encoding="utf-8"), body)

    def test_wrong_tag_does_not_write(self):
        output = self.root / "github"
        notes = self.root / "notes"
        output.write_bytes(b"kept\n")
        for tag in ("", VERSION, "v1.20.1", "v1.20.0-rc", "v1.20.0\n"):
            with self.subTest(tag=tag):
                self.invoke("--tag", tag, "--github-output", str(output), "--notes", str(notes),
                            success=False)
                self.assertEqual(output.read_bytes(), b"kept\n")
                self.assertFalse(notes.exists())

    def test_invalid_metadata(self):
        for key, values in {
            "CFBundleShortVersionString": ["1.0", "01.20.0", "1.20.00", "1.20.0.1", "1.20.0+2", "１.20.0", 1],
            "CFBundleVersion": ["", "0", "01", "-2", "4.1", "2a", " 2", 2, True],
            "CFBundleIdentifier": ["org.example.app"],
            "LSMinimumSystemVersion": ["26.0", "27.1"],
        }.items():
            for value in [None, *values]:
                with self.subTest(key=key, value=value):
                    info = INFO.copy()
                    if value is None:
                        del info[key]
                    else:
                        info[key] = value
                    self.plist.write_bytes(plistlib.dumps(info))
                    self.assertIn(key, self.invoke(success=False).stderr)

    def test_corrupt_plist(self):
        for data in (b"not a plist", b"<?xml version='1.0'?><plist>", plistlib.dumps([])):
            with self.subTest(data=data):
                self.plist.write_bytes(data)
                self.invoke(success=False)

    def test_invalid_changelog_does_not_write(self):
        output = self.root / "github"
        for log in ("", LOG.replace(VERSION, "1.2.0"), LOG + HEADER + "\n重复\n",
                    LOG.replace(BODY, "  \n\t"), LOG.replace("2024-02-29", "2023-02-29"),
                    LOG.replace("2024-02-29", "2024-2-9"), LOG.replace(" - 2024-02-29", "")):
            with self.subTest(log=log):
                self.log.write_text(log, encoding="utf-8")
                self.invoke("--github-output", str(output), success=False)
                self.assertFalse(output.exists())
        self.log.unlink()
        self.invoke(success=False)

    def test_conflicting_output_paths(self):
        self.invoke("--notes", str(self.log), success=False)
        self.invoke("--notes", "notes", "--github-output", "./notes", success=False)
        self.assertEqual(self.log.read_text(encoding="utf-8"), LOG)


if __name__ == "__main__":
    unittest.main()
