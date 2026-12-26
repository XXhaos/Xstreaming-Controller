"""Regenerate optional Finder layout metadata with the ds-store Python package.
The generated file is in Resources, so ordinary builds do not need Python.
"""
from pathlib import Path
import unicodedata
from ds_store import DSStore

target = Path(__file__).resolve().parents[1] / "Resources" / "Installer.layout"
with DSStore.open(str(target), "w+") as layout:
    root = layout["."]
    root["vSrn"] = ("long", 1)
    root["bwsp"] = {
        "ShowStatusBar": False, "ShowToolbar": False, "ShowSidebar": False,
        "ContainerShowSidebar": False, "PreviewPaneVisibility": False,
        "ShowTabView": False, "ShowPathbar": False, "SidebarWidth": 0,
        "WindowBounds": "{{210, 170}, {660, 265}}",
    }
    root["icvl"] = (b"type", b"icnv")
    root["icvp"] = {
        "viewOptionsVersion": 1, "backgroundType": 0, "arrangeBy": "none",
        "showIconPreview": True, "showItemInfo": False, "labelOnBottom": True,
        "iconSize": 106.0, "textSize": 13.0, "gridSpacing": 165.0,
        "gridOffsetX": 0.0, "gridOffsetY": 0.0,
        "scrollPositionX": 0.0, "scrollPositionY": 0.0,
    }
    for name, x in [("XStreaming Controller.app", 123), ("Applications", 338), ("安装与使用.txt", 552)]:
        layout[unicodedata.normalize("NFD", name)]["Iloc"] = (x, 107)
