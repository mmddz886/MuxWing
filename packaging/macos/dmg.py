# Settings loaded by dmgbuild from the repository root.
app = "build/macos/Build/Products/Release/MuxWing.app"
files = [app]
symlinks = {"Applications": "/Applications"}
icon = app + "/Contents/Resources/AppIcon.icns"
background = "build/background.png"
window_rect = ((180, 160), (600, 360))
icon_locations = {"MuxWing.app": (150, 186), "Applications": (450, 186)}
icon_size = 96
text_size = 13
format = "UDZO"
