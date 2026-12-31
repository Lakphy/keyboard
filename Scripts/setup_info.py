"""Share the version and icon with the embedded IME, but never its IMK or TIS keys."""

from pathlib import Path
import plistlib
import sys


def setup_info():
    service = plistlib.loads((Path(__file__).resolve().parents[1] / "Packaging/Info.plist").read_bytes())
    info = {key: value for key, value in service.items() if key.startswith("CFBundle")
            or key in ("LSMinimumSystemVersion", "NSPrincipalClass")}
    info["CFBundleIdentifier"] = "org.lakphy.keyboard"
    return plistlib.dumps(info)


if __name__ == "__main__":
    Path(sys.argv[1]).write_bytes(setup_info())
