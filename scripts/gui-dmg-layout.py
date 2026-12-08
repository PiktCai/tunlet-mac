# Build-time Finder layout. No translated artwork or extra installer code.
import os

application = defines["app"]
files = [application]
symlinks = {"Applications": "/Applications"}
icon_locations = {os.path.basename(application): (140, 120), "Applications": (500, 120)}
background = defines["background"]
window_rect = ((100, 100), (640, 280))
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
default_view = "icon-view"
arrange_by = None
icon_size = 112
text_size = 13
format = "UDZO"
