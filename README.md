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
- **Clear**: clear selection/target.

Overlay: blue = leaf slice, yellow = mid-level atlas (has child slices).
