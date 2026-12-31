"""Regenerate FinderLayout when changing the DMG window or icon positions.

Use Python with ds_store 1.3.4 and mac_alias 2.2.4 for this step only.
The checked-in layout lets CI package offline, without automating Finder.
"""
from pathlib import Path

from ds_store import DSStore
from mac_alias.alias import Alias, TargetInfo, VolumeInfo, ALIAS_NO_CNID
from mac_alias.utils import mac_epoch


# Use a volume-relative target. No private staging paths or build-machine
# file IDs belong in a disk image that is mounted on another Mac.
volume = VolumeInfo("keyboard", mac_epoch, b"H+", 0, 0, b"\0\0", posix_path="/Volumes/keyboard")
target = TargetInfo(0, ".background.tiff", 2, ALIAS_NO_CNID, mac_epoch, bytes(4), bytes(4),
                    folder_name="keyboard", carbon_path="keyboard:.background.tiff",
                    posix_path="/.background.tiff")

with DSStore.open(str(Path(__file__).with_name("FinderLayout")), "w+") as store:
    folder = store["."]
    folder["vSrn"] = ("long", 1)
    folder["icvl"] = ("type", b"icnv")
    folder["bwsp"] = {
        # Includes Finder's 32 pt title bar above the 620 x 330 pt artwork.
        "WindowBounds": "{{310, 290}, {620, 362}}",
        "ShowStatusBar": False, "ShowTabView": False, "ShowToolbar": False,
        "ShowPathbar": False, "ShowSidebar": False, "ContainerShowSidebar": False,
        "PreviewPaneVisibility": False,
    }
    folder["icvp"] = {
        "viewOptionsVersion": 1, "arrangeBy": "none",
        # Without these colour fields Finder ignores the entire icon view.
        "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
        "backgroundType": 2, "backgroundImageAlias": Alias(volume=volume, target=target).to_bytes(),
        "gridOffsetX": 0.0, "gridOffsetY": 0.0, "gridSpacing": 100.0,
        "showIconPreview": True, "showItemInfo": False, "labelOnBottom": True,
        "textSize": 14.0, "iconSize": 110.0,
        "scrollPositionX": 0.0, "scrollPositionY": 0.0,
    }
    store["keyboard.app"]["Iloc"] = (157, 150)
    store["Applications"]["Iloc"] = (463, 150)
