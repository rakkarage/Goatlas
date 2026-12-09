# 🗺️ Goatlas

Small Godot 4 tool for inspecting and repacking `AtlasTexture` slices.

## Run

- Open the project in Godot 4.
- Run `AtlasPacker.tscn`.

## Use

- **Root**: folder to scan for `.tres` `AtlasTexture` files (browse or type a path; can be another Godot project).
- **Scan**: rebuild the view.
- **Fit**: fit the atlas view.
- **Select**: click a slice (Shift/Ctrl to multi-select). Click empty space inside a group to set it as the Pack target.
- **Unpack**: write selected slices out as individual `.webp` images and point their `.tres` files at them.
- **Pack**: pack selected slices into one atlas sheet (new file, or append into the selected target group) and rewrite the selected `.tres` regions.
- **Pack Images**: pick loose images (multi-select; Ctrl+A for a whole folder), pack them into one atlas sheet, and generate an `AtlasTexture` `.tres` per image (so they can be scanned/edited like any other slices).
- **Clear**: clear selection/target.

Overlay (entries): leaf = thin blue outline, mid-level atlas (has child slices) = normal orange outline. Root/group sheets = thick outline (yellow when set as Pack target). Selected = green, hover = white outline.
