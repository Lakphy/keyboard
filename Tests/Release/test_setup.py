"""Check the two Launch Services identities without installing either app."""

from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]


class SetupMetadataTests(unittest.TestCase):
    def test_only_the_embedded_service_is_an_input_method(self):
        service = plistlib.loads((ROOT / "Packaging/Info.plist").read_bytes())
        with tempfile.TemporaryDirectory() as work:
            output = Path(work) / "Info.plist"
            subprocess.run([sys.executable, "-B", str(ROOT / "Scripts/setup_info.py"), str(output)],
                           cwd=work, check=True)
            setup = plistlib.loads(output.read_bytes())

        identifier = "org.lakphy.inputmethod.keyboard"
        self.assertEqual(service["CFBundleIdentifier"], identifier)
        self.assertEqual(service["TISInputSourceID"], identifier)
        self.assertIn(identifier + ".Pinyin", service["ComponentInputModeDict"]["tsInputModeListKey"])
        self.assertTrue(service["LSUIElement"])
        self.assertEqual(setup["CFBundleIdentifier"], "org.lakphy.keyboard")
        self.assertNotIn("LSUIElement", setup)
        self.assertFalse(any(key.startswith(("InputMethod", "TIS", "tsInput", "ComponentInput"))
                             for key in setup))
        for key in ("CFBundleVersion", "CFBundleShortVersionString", "CFBundleExecutable",
                    "CFBundleIconName", "CFBundleIconFile", "LSMinimumSystemVersion"):
            self.assertEqual(setup[key], service[key])
