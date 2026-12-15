"""Set Finder's icon positions and background for the mounted installer."""

from pathlib import Path
import sys

from ds_store import DSStore
from mac_alias import Alias


# mac_alias uses the system mount path, which expands /tmp to /private/tmp.
volume = Path(sys.argv[1]).resolve()
app_name = sys.argv[2]
background = Alias.for_file(str(volume / ".background.tiff")).to_bytes()

with DSStore.open(str(volume / ".DS_Store"), "w+") as layout:
    layout["."]["vSrn"] = ("long", 1)
    layout["."]["icvl"] = ("type", "icnv")
    layout["."]["bwsp"] = {
        "WindowBounds": "{{200, 160}, {540, 448}}",
        "SidebarWidth": 180,
        "ShowSidebar": False,
        "ContainerShowSidebar": False,
        "ShowToolbar": False,
        "ShowStatusBar": False,
        "ShowPathbar": False,
        "ShowTabView": False,
        "PreviewPaneVisibility": False,
    }
    layout["."]["icvp"] = {
        "viewOptionsVersion": 1,
        "backgroundType": 2,
        "backgroundImageAlias": background,
        "backgroundColorRed": 1.0,
        "backgroundColorGreen": 1.0,
        "backgroundColorBlue": 1.0,
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "gridSpacing": 52.0,
        "arrangeBy": "none",
        "showIconPreview": True,
        "showItemInfo": False,
        "labelOnBottom": True,
        "textSize": 13.0,
        "iconSize": 108.0,
        "scrollPositionX": 0.0,
        "scrollPositionY": 0.0,
    }
    layout[app_name]["Iloc"] = (142, 176)
    layout["Applications"]["Iloc"] = (398, 176)
