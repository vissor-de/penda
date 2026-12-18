# dmgbuild settings for Penda's DMG (step RL1). make-dmg.sh passes app and background with -D.
# No Finder and no AppleScript: dmgbuild writes the window's layout into .DS_Store itself.
import os.path

app = defines["app"]  # noqa: F821 (dmgbuild provides `defines`)
background = defines["background"]  # noqa: F821
app_name = os.path.basename(app)

format = "UDZO"
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}

window_rect = ((200, 200), (660, 420))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_icon_preview = False

icon_size = 128
text_size = 13
icon_locations = {app_name: (165, 190), "Applications": (495, 190)}
arrange_by = None
