"""Exercise a miniature Git snapshot without opening the developer's private archive."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[2] / "Tools/Offline/archive.py"


class ArchiveTest(unittest.TestCase):
    def setUp(self):
        identity = patch.dict(os.environ, {
            "GIT_AUTHOR_NAME": "Archive Test", "GIT_COMMITTER_NAME": "Archive Test",
            "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_EMAIL": "test@example.invalid",
            "GIT_CONFIG_GLOBAL": os.devnull,
        })
        identity.start()
        self.addCleanup(identity.stop)
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.root = self.base / "original"
        self.root.mkdir()
        self.git("init", "-q")
        tools = self.root / "Tools/Offline"
        tools.mkdir(parents=True)
        # Small blocks exercise multipart storage and repeated-block deduplication.
        (tools / "archive.py").write_text(SCRIPT.read_text().replace("CHUNK = 64 << 20", "CHUNK = 7"))
        for group in ("language", "language-eval", "environment", "experiments"):
            (tools / (group + ".txt")).write_text("")
        (tools / "lexicon.txt").write_text("build/samples\ninputs/source\n")
        (self.root / "Data").mkdir()
        (self.root / "Data/model").write_bytes(b"model")
        (self.root / "build/samples").mkdir(parents=True)
        self.payload = b"example" * 15 + b"."
        for name in ("a", "b"):
            (self.root / "build/samples" / name).write_bytes(self.payload)
        (self.root / "build/samples/a").chmod(0o700)
        (self.root / "OfflineData/files/inputs").mkdir(parents=True)
        (self.root / "OfflineData/files/inputs/source").write_text("raw")
        self.git("add", "Data", "Tools")
        self.command("capture")
        self.git("add", "OfflineData/manifest.json")
        self.git("-c", "commit.gpgsign=false", "commit", "-qm", "test")
        self.git("tag", "-a", "v0.11.0", "-m", "historical baseline")

    def git(self, *args):
        subprocess.run(["git", *args], cwd=self.root, check=True)

    def command(self, *args, error=False):
        result = subprocess.run([sys.executable, "-B", "Tools/Offline/archive.py", *args],
                                cwd=self.root, capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, not error, result.stdout + result.stderr)
        return result

    def test_portable_restore(self):
        bundle = self.base / "backup.bundle"
        self.command("export", "--output", str(bundle))
        self.command("export", "--output", str(bundle), error=True)
        self.root = self.base / "restored"
        self.root.mkdir()
        self.git("init", "-q")
        self.git("fetch", "-q", "--tags", str(bundle), "HEAD:refs/remotes/bundle/source",
                 "refs/keyboard/offline/*:refs/keyboard/offline/*")
        self.git("checkout", "-q", "-b", "restored", "refs/remotes/bundle/source")
        self.git("show-ref", "--verify", "--quiet", "refs/tags/v0.11.0")
        self.command("verify")
        self.command("stage")
        self.command("stage")
        a = self.root / "build/samples/a"
        self.assertEqual(a.read_bytes(), self.payload)
        self.assertTrue(os.access(a, os.X_OK))
        self.assertFalse(os.access(a.with_name("b"), os.X_OK))
        self.assertEqual((self.root / "OfflineData/files/inputs/source").read_text(), "raw")
        a.write_bytes(b"new")
        self.command("stage", error=True)
        self.assertEqual(a.read_bytes(), b"new")
        self.command("verify")
        shutil.rmtree(self.root / "build")
        self.command("stage")
        self.assertEqual(a.read_bytes(), self.payload)

    def test_tamper_and_redirection(self):
        item = self.root / "OfflineData/files/build/samples/a"
        item.write_text("corrupt")
        self.command("verify", error=True)
        self.command("restore", error=True)
        self.assertEqual(item.read_text(), "corrupt")
        item.unlink()
        self.command("restore")
        self.assertEqual(item.read_bytes(), self.payload)
        item.unlink()
        item.symlink_to(self.base / "outside")
        self.command("restore", error=True)
        self.assertFalse((self.base / "outside").exists())
        (self.root / "Data/model").write_text("bad")
        self.command("info", error=True)

    def test_extend_snapshot(self):
        manifest = self.root / "OfflineData/manifest.json"
        original = manifest.read_bytes()
        self.command("capture")
        self.assertEqual(manifest.read_bytes(), original)
        (self.root / "build/samples/c").write_text("a new input")
        self.command("capture")
        self.assertNotEqual(manifest.read_bytes(), original)
        self.command("verify")
        (self.root / "build/samples/a").write_bytes(b"local changes")
        self.command("capture", error=True)
        manifest.write_bytes(original)
        self.command("verify")

    def test_qwen_build_inputs_only(self):
        self.command("stage", "--group", "qwen", error=True)
        qwen = self.root / "build/v19/qwen"
        inputs = {"model.gguf", "library.tar.gz", "include/llama.h", "include/gguf.h",
                  "include/ggml.h", "include/ggml-alloc.h", "include/ggml-backend.h",
                  "include/ggml-cpu.h", "include/ggml-opt.h"}
        for name in inputs | {"runtime/score", "runtime/model.gguf", "teacher-scores.tsv"}:
            (qwen / name).parent.mkdir(parents=True, exist_ok=True)
            (qwen / name).write_text(name)
        (self.root / "Tools/Offline/language.txt").write_text("build/v19/qwen\n")
        self.command("capture")
        shutil.rmtree(self.root / "build")
        shutil.rmtree(self.root / "OfflineData/files")
        self.command("stage", "--group", "qwen")
        for base in (self.root, self.root / "OfflineData/files"):
            files = {p.relative_to(base).as_posix() for p in (base / "build").rglob("*") if p.is_file()}
            self.assertEqual(files, {"build/v19/qwen/" + name for name in inputs})
        self.command("verify", "--group", "qwen")
        (qwen / "model.gguf").write_text("edited")
        self.command("stage", "--group", "qwen", error=True)
        self.assertEqual((qwen / "model.gguf").read_text(), "edited")
        result = self.command("export", "--group", "qwen", "--output", str(self.base / "q.bundle"), error=True)
        self.assertIn("always includes the entire snapshot", result.stderr)


if __name__ == "__main__":
    unittest.main()
