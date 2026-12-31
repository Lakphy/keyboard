"""Exercise the release metadata with tiny fixtures, without downloading weights."""

import hashlib
import json
from pathlib import Path
import plistlib
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Scripts"))
import archive_paths
import qwen_bundle as qwen
sys.path.pop(0)


class QwenBundleTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.setup = Path(scratch.name) / "keyboard.app"
        self.app = self.setup / "Contents/Helpers/keyboard.app"
        contents = self.app / "Contents"
        self.resources = contents / "Resources/LocalQwen"
        self.resources.mkdir(parents=True)
        self.manifest = self.resources / "manifest.json"
        self.info = contents / "Info.plist"
        shutil.copyfile(qwen.ROOT / "Packaging/Info.plist", self.info)
        for name, key in (("model.gguf", "MODEL"), ("llama-LICENSE", "LICENSE")):
            path = self.resources / name
            path.write_bytes(name.encode())
            override = patch.object(qwen, key, qwen.digest(path))
            override.start()
            self.addCleanup(override.stop)
        self.helper = contents / "Helpers/score"
        self.helper.parent.mkdir()
        self.helper.write_bytes(b"score")
        self.frameworks = contents / "Frameworks"
        self.frameworks.mkdir()
        for name in qwen.LIBRARIES:
            (self.frameworks / name).write_bytes(name.encode())
        qwen.bundle(self.app, seal=True)

    def test_signing_requires_new_manifest_and_plist_digest(self):
        manifest = self.manifest.read_bytes()
        self.assertEqual(set(json.loads(manifest)), qwen.LIBRARIES | {"score"})
        self.assertEqual(plistlib.loads(self.info.read_bytes())[qwen.KEY],
                         hashlib.sha256(manifest).hexdigest())
        for target in [self.helper, self.frameworks / "libllama.0.dylib"]:
            target.write_bytes(target.read_bytes() + b"new signature")
            with self.assertRaises(ValueError):
                qwen.bundle(self.app, seal=False)
            qwen.bundle(self.app, seal=True)
            qwen.bundle(self.app, seal=False)
        self.manifest.write_bytes(manifest)
        with self.assertRaises(ValueError):
            qwen.bundle(self.app, seal=False)

    def test_rejects_model_damage_even_when_resealing(self):
        (self.resources / "model.gguf").write_bytes(b"corrupt")
        with self.assertRaises(ValueError):
            qwen.bundle(self.app, seal=True)

    def test_check_requires_success_and_the_final_marker(self):
        with patch.object(qwen.subprocess, "run") as run, patch("builtins.print"):
            result = run.return_value
            result.returncode = 0
            result.stdout = "preview"
            with self.assertRaises(ValueError):
                qwen.smoke_test(self.app)
            result.stdout = "关闭千问后已停止增强\n"
            qwen.smoke_test(self.app)
            result.returncode = 1
            with self.assertRaises(ValueError):
                qwen.smoke_test(self.app)

    def test_rejects_stale_input_method_metadata(self):
        metadata = plistlib.loads(self.info.read_bytes())
        metadata["CFBundleVersion"] = "0"
        self.info.write_bytes(plistlib.dumps(metadata))
        with self.assertRaises(ValueError):
            qwen.bundle(self.app, seal=True)

    def test_rejects_extraneous_or_linked_code(self):
        library = self.frameworks / "libllama.0.dylib"
        extra = self.frameworks / "libextra.0.dylib"
        extra.write_bytes(library.read_bytes())
        with self.assertRaises(ValueError):
            qwen.bundle(self.app, seal=True)
        extra.unlink()
        self.helper.unlink()
        self.helper.symlink_to(library)
        with self.assertRaises(ValueError):
            qwen.bundle(self.app, seal=True)

    def test_only_excludes_exact_upstream_path_in_expected_libraries(self):
        guide = self.setup.parent / "Install.txt"
        guide.write_bytes(b"sample")
        library = self.frameworks / "libllama.0.dylib"
        library.write_bytes(b"\0" + archive_paths.UPSTREAM + b"src/llama.cpp")
        archive_paths.verify_paths(self.setup, guide)
        self.helper.write_bytes(library.read_bytes())
        with self.assertRaises(ValueError):
            archive_paths.verify_paths(self.setup, guide)
        self.helper.write_bytes(b"score")
        library.write_bytes(library.read_bytes() + b"\0/Users/private/path")
        with self.assertRaises(ValueError):
            archive_paths.verify_paths(self.setup, guide)
