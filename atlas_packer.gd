extends Control

## Visual atlas mapper/packer.
##
## Scans AtlasTexture .tres files, shows where each slice lives on its source
## image, and can break slices into their own images or pack selected slices
## into one shared atlas.

#region 📐 Constants

# paths
const DEFAULT_ROOT := ""
const DEFAULT_PACK_OUTPUT := "res://Packed.webp"
const PACK_FILE_NAME := "Packed.webp"
# Which files in a folder this tool produced, so a sheet is never packed into
# the next sheet: the sprites of the old sheet would be copied again and again.
#
# The list lives in the app's own data folder now, so a project folder stays
# clean. The old sidecar that sat in the folder is read once to move its
# contents over and is then removed.
const LEGACY_PACK_REGISTRY_NAME := ".atlas_packer.json"
const USER_PACK_REGISTRY := "user://atlas_packer_registry.json"

# Sheet sizes that can be picked with one click. A height of 0 means the sheet
# grows downwards as needed.
const SIZE_PRESETS := [
	{"label": "Custom", "width": 0, "height": 0},
	{"label": "Free (grows down)", "width": 0, "height": 0},
	{"label": "512 x 512", "width": 512, "height": 512},
	{"label": "1024 x 1024", "width": 1024, "height": 1024},
	{"label": "2048 x 2048", "width": 2048, "height": 2048},
	{"label": "4096 x 4096", "width": 4096, "height": 4096},
]

# layout
const PAD := 24.0
const GROUP_GAP := 48.0
const CHECKER_SIZE := 8

# packing defaults; the top bar overrides them
const PACK_MAX_WIDTH := 1024
const PACK_GUTTER := 2 # transparent gap between sprites (stops texture bleeding)

# What Pack Images writes. One button, several shapes of output:
#   - an atlas plus one AtlasTexture .tres per image (named, but one file each)
#   - an atlas plus a single SpriteFrames .tres holding every slice
#   - the atlas image on its own
#   - every image separated into its own file, no atlas at all
enum OutputMode {
	SLICES_PER_TILE,
	SPRITE_FRAMES,
	ATLAS_ONLY,
	SEPARATE_IMAGES,
}

# debug
const VERBOSE := false # true -> spam per-file resolution debug output

# colours
const CHECKER_A := Color(0.55, 0.55, 0.55, 1.0)
const CHECKER_B := Color(0.47, 0.47, 0.47, 1.0)
const COLOR_GROUP_BORDER := Color(0.6, 0.6, 0.65, 0.95)
const COLOR_GROUP_LABEL := Color(0.9, 0.9, 0.85, 0.9)
const COLOR_SLICE_FILL := Color(0.2, 0.7, 1.0, 0.12)
const COLOR_SLICE_LINE := Color(0.2, 0.7, 1.0, 0.9)
const COLOR_MID_FILL := Color(1.0, 0.65, 0.1, 0.12)
const COLOR_MID_LINE := Color(1.0, 0.65, 0.1, 0.95)
const COLOR_SELECTED_FILL := Color(0.2, 0.95, 0.35, 0.22)
const COLOR_SELECTED_LINE := Color(0.2, 0.95, 0.35, 1.0)
const COLOR_HOVER_LINE := Color(1.0, 1.0, 1.0, 0.95)
const COLOR_SLICE_LABEL := Color(1, 1, 1, 0.85)

#endregion

#region 🧠 State

# nodes
@onready var _root_input: LineEdit = %RootInput
@onready var _status: TextEdit = %Status
@onready var _canvas: Control = %Canvas
@onready var _pack_dialog: FileDialog = %PackDialog
@onready var _browse_dialog: FileDialog = %BrowseDialog
@onready var _pack_images_dialog: FileDialog = %PackImagesDialog
@onready var _pixel_art: CheckBox = %PixelArt

# scanned atlas data
var _groups: Array[Dictionary] = [] # one per source image
var _entries: Array[Dictionary] = [] # every AtlasTexture slice, in draw order
var _selected: Dictionary = {} # entry index -> true
var _hover_index := -1
var _hover_indices: Array[int] = []
var _target_group_index := -1

# view
var _zoom := 1.0
var _pan := Vector2(24, 24)
var _panning := false
var _pan_mouse_origin := Vector2.ZERO
var _pan_origin := Vector2.ZERO
var _checker_tex: Texture2D = null

# pack-images flow
var _pack_folder_files: Array[String] = []
var _output_mode: int = OutputMode.SLICES_PER_TILE
# Packing numbers, editable in the top bar.
var _gutter: int = PACK_GUTTER
var _sheet_width: int = PACK_MAX_WIDTH
var _sheet_height: int = 0 # 0 = the sheet grows downwards
# True while a size preset is applied, so the spin boxes do not fight back and
# turn the preset into "Custom" again.
var _applying_preset := false

# written this session: the editor cache is stale for these
var _written_tres: Dictionary = {} # tres_path -> written text
var _written_images: Dictionary = {} # image path -> true (import may lag/stale)
# Sheets this tool produced. A sheet that we generated must never be packed
# into a new sheet, or the sprites end up nested row after row.
var _generated_sheets: Dictionary = {} # absolute path -> true
# The sheet the tool wrote last. It stays on screen even when no .tres points
# at it yet: a fresh sheet has no slice resources until they are written.
var _focus_sheet := ""

# Every .tres that was found during the last scan. Kept so the tool can ask
# the question "does anything still point at this sheet?" without walking the
# whole folder again for every sheet.
var _scanned_tres_paths: Array[String] = []
# The .tres files per folder, cached for the same reason.
var _tres_cache: Dictionary = {}

# Where res:// points for the folder we are scanning.
# "" means "the project this tool is running in" (editor / in-project use).
# Otherwise it is an absolute directory on disk: either another Godot project
# (found via its project.godot) or the scanned folder itself when it is a
# loose texture folder with no project around it.
var _res_base := ""

#endregion

#region ♻️ Lifecycle

func _ready() -> void:
	%Browse.pressed.connect(_on_browse_pressed)
	%Scan.pressed.connect(_scan)
	%Fit.pressed.connect(_fit_view)
	%Unpack.pressed.connect(_unpack_selected)
	%Pack.pressed.connect(_on_pack_pressed)
	%PackFolder.pressed.connect(_on_pack_folder_pressed)
	%Clear.pressed.connect(_clear_selection)
	%SelectAll.pressed.connect(_select_all)
	%OutputMode.item_selected.connect(_on_output_mode_selected)
	%Gutter.value = _gutter
	%Gutter.value_changed.connect(_on_gutter_changed)
	%SheetWidth.value = _sheet_width
	%SheetWidth.value_changed.connect(_on_sheet_width_changed)
	_fill_size_presets()
	var height_box := _ui("%SheetHeight") as SpinBox
	if height_box != null:
		height_box.value = _sheet_height
		height_box.value_changed.connect(_on_sheet_height_changed)
	var preset_button := _ui("%SizePreset") as OptionButton
	if preset_button != null:
		preset_button.item_selected.connect(_on_size_preset_selected)
	var snap_button := _ui("%SnapTogether") as Button
	if snap_button != null:
		snap_button.pressed.connect(_snap_together)
	var clean_button := _ui("%CleanUnused") as Button
	if clean_button != null:
		clean_button.pressed.connect(_clean_unused_sheets)
	# Files that are dropped on the window are packed like "Pack Images" does.
	if _canvas.has_method("set_drag_forwarding"):
		# The canvas covers the whole window, so the drops are handled through
		# it instead of only over the bars.
		_canvas.set_drag_forwarding(Callable(self, "_forward_drag_data"), Callable(self, "_can_drop_data"), Callable(self, "_drop_data"))
	_browse_dialog.dir_selected.connect(_on_dir_selected)
	_pack_images_dialog.files_selected.connect(_on_pack_folder_files_selected)
	_pack_images_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILES
	_pack_dialog.file_selected.connect(_on_pack_file_selected)
	_pack_dialog.canceled.connect(_on_pack_dialog_canceled)
	# The scene file ships the right modes, but set them here too: the tool is
	# often dropped into an existing project with an older copy of the scene.
	_pack_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	_browse_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	_pack_images_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILES
	# ACCESS_USERDATA would only let the dialogs see user:// - the whole point
	# of this tool is to reach into the project and into arbitrary folders.
	_pack_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_browse_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_pack_images_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_canvas.draw.connect(_draw_canvas)
	_canvas.gui_input.connect(_on_canvas_gui_input)
	_canvas.resized.connect(_canvas.queue_redraw)
	_pixel_art.toggled.connect(_on_pixel_art_toggled)
	_pixel_art.button_pressed = ProjectSettings.get_setting("rendering/textures/canvas_textures/default_texture_filter", 0) == 0
	_apply_pixel_art(_pixel_art.button_pressed)
	_pack_dialog.current_path = DEFAULT_PACK_OUTPUT
	_apply_cli_root()
	_scan()

func _apply_cli_root() -> void:
	# Launch straight into a folder:
	#   AtlasPacker --root /path/to/project
	#   AtlasPacker /path/to/project
	var args := OS.get_cmdline_user_args()
	var explicit := not args.is_empty()
	if not explicit:
		args = OS.get_cmdline_args()
		if args.size() > 0:
			args = args.slice(1) # drop the executable path
	for i in args.size():
		var a := String(args[i])
		if a == "--root" or a == "-r":
			if i + 1 < args.size():
				var val := String(args[i + 1])
				if _is_root_dir_arg(val):
					_root_input.text = val
					return
			continue
		if a.begins_with("--root="):
			var val := a.substr(a.find("=") + 1)
			if _is_root_dir_arg(val):
				_root_input.text = val
				return
		if not a.begins_with("-"):
			# Ignore scene/resource files Godot passes as startup args (e.g. res://atlas_packer.tscn).
			if _is_root_dir_arg(a):
				_root_input.text = a
				return
			# Keep scanning; only an existing directory is accepted as root.
			continue

func _is_root_dir_arg(value: String) -> bool:
	var v := value.strip_edges()
	if v == "":
		return false
	# Never treat a scene/script/resource file as a scan root.
	var lower := v.to_lower()
	if lower.ends_with(".tscn") or lower.ends_with(".scn") or lower.ends_with(".res") or lower.ends_with(".tres") or lower.ends_with(".gd"):
		return false
	var abs_path := ProjectSettings.globalize_path(v) if v.begins_with("res://") else v
	return DirAccess.dir_exists_absolute(abs_path)

func _on_pixel_art_toggled(checked: bool) -> void:
	_apply_pixel_art(checked)

func _ui(node_name: String) -> Node:
	# A node of the scene, or null when an older copy of the scene is used without
	# it. Every control that was added later is optional that way, so the tool
	# still runs in a project that has an older scene file.
	return get_node_or_null(NodePath(node_name))

func _apply_pixel_art(checked: bool) -> void:
	# Live pixel-art preview: nearest filtering + 2D snapping.
	_canvas.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST if checked else CanvasItem.TEXTURE_FILTER_LINEAR
	get_viewport().snap_2d_transforms_to_pixel = checked
	get_viewport().snap_2d_vertices_to_pixel = checked
	_canvas.queue_redraw()

func _on_browse_pressed() -> void:
	var current := _root_input.text.strip_edges()
	if current == "":
		current = DEFAULT_ROOT
	# Native OS folder picker on desktop.
	if DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE):
		var start := _scan_root_dir()
		if start == "":
			start = _abs_path("res://")
		DisplayServer.file_dialog_show("Open a Directory", start, "", false, DisplayServer.FILE_DIALOG_MODE_OPEN_DIR, [], _on_native_dir_selected)
		return
	# Fallback: Godot's own FileDialog in filesystem access mode.
	if current != "":
		var abs_current := _abs_path(current)
		if DirAccess.dir_exists_absolute(abs_current):
			_browse_dialog.current_dir = abs_current
	_browse_dialog.popup_centered()

func _on_native_dir_selected(status: bool, selected_paths: PackedStringArray, _selected_filter_index: int) -> void:
	if not status or selected_paths.is_empty():
		return
	_on_dir_selected(selected_paths[0])

func _on_dir_selected(dir: String) -> void:
	var localized := ProjectSettings.localize_path(dir)
	_root_input.text = localized if localized.begins_with("res://") else dir
	_scan()

#endregion

#region 🔍 Scan

func _scan() -> void:
	_groups.clear()
	_entries.clear()
	_selected.clear()
	_hover_index = -1
	_hover_indices.clear()
	_target_group_index = -1

	var root := _root_input.text.strip_edges()
	if root == "":
		root = DEFAULT_ROOT
	if root == "":
		_status.text = "Pick a root folder to scan."
		_canvas.queue_redraw()
		return
	_res_base = _resolve_res_base(root)
	var tres_paths := _list_tres_files(root)
	_scanned_tres_paths = tres_paths
	_tres_cache.clear()
	# The old sidecar is moved into the app data, so a project folder does not
	# keep a file that only this tool cared about.
	var migrated := _migrate_legacy_registries(root)
	var by_source: Dictionary = {}
	# First pass: collect AtlasTexture entries and mark mid-level textures.
	#
	# NOTE: the entries are read with _read_atlas_entry(), which parses the .tres
	# text from disk (and from the in-memory overrides we just wrote). Going
	# through ResourceLoader here would resolve the atlas chain through the
	# engine resource cache, where a freshly re-written parent .tres is still
	# the stale instance pointing at the old atlas -- so sub-atlas slices kept
	# being drawn on the old atlas until the tool was reopened.
	var raw: Array[Dictionary] = []
	for path in tres_paths:
		var entry := _read_atlas_entry(path)
		if entry.is_empty():
			continue
		raw.append(entry)

	# Mark mids and child counts.
	#
	# Keys are resolved to absolute paths: a child's atlas ref is written as
	# res://something.tres while the parent's own path may be an absolute
	# folder path, so comparing the raw strings would miss every mid-level
	# atlas when scanning a folder outside the running project.
	var child_count: Dictionary = {}
	var by_abs_path: Dictionary = {}
	for item in raw:
		by_abs_path[_abs_path(String(item["tres_path"]))] = item
		var parent_path: String = item["parent_path"]
		child_count[_abs_path(parent_path)] = int(child_count.get(_abs_path(parent_path), 0)) + 1
	for item in raw:
		var path: String = item["tres_path"]
		item["children"] = int(child_count.get(_abs_path(path), 0))
		item["is_mid"] = int(item["children"]) > 0
	# Label stagger slot: how many nested slices share this slice's top-left
	# corner. Counting ancestors locally (instead of taking the global longest
	# chain depth) keeps each stack dense: a root atlas that has a deep branch
	# elsewhere must not be pushed down at a corner where only one parent sits
	# above it, otherwise an empty label line appears.
	for item in raw:
		item["label_depth"] = 0
	for item in raw:
		var corner: Vector2i = (item["region"] as Rect2i).position
		var cur := _abs_path(String(item.get("parent_path", "")))
		var guard := 0
		while by_abs_path.has(cur) and guard < 32:
			guard += 1
			var parent_item: Dictionary = by_abs_path[cur]
			cur = _abs_path(String(parent_item.get("parent_path", "")))
			if (parent_item["region"] as Rect2i).position == corner:
				parent_item["label_depth"] = int(parent_item.get("label_depth", 0)) + 1

	# Group by the *physical* image, not by the path spelling used in the
	# .tres. The same sheet referenced as "res://x/Packed.webp" and as an
	# absolute path used to end up as two groups, so the canvas drew the very
	# same complete sheet once per spelling.
	for item in raw:
		var source_path: String = item["source_image_path"]
		var group_key := _group_key(source_path)
		if not by_source.has(group_key):
			by_source[group_key] = {"path": source_path, "items": []}
		(by_source[group_key]["items"] as Array).append(item)

	var x := 0.0
	var keys := by_source.keys()
	keys.sort()
	for key in keys:
		var bucket: Dictionary = by_source[key]
		var items: Array = bucket["items"]
		items.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var ra: Rect2i = a["region"]
			var rb: Rect2i = b["region"]
			if ra.position.y != rb.position.y:
				return ra.position.y < rb.position.y
			if ra.position.x != rb.position.x:
				return ra.position.x < rb.position.x
			return String(a["name"]) < String(b["name"])
		)
		var group := _make_group(String(bucket["path"]), String(key), items)
		group["pos"] = Vector2(x, 0)
		_groups.append(group)
		for item in items:
			item["group_index"] = _groups.size() - 1
			item["index"] = _entries.size()
			_entries.append(item)
		x += float((group["size"] as Vector2i).x) + GROUP_GAP

	# The sheet the tool wrote last is shown even when nothing references it
	# yet. Without this a fresh sheet has no group at all and the canvas looks
	# empty, which reads as "nothing happened".
	if _focus_sheet != "" and _group_for_path(_focus_sheet).is_empty() and _is_under_root(_focus_sheet, root):
		var focus_group := _make_group(_focus_sheet, _focus_sheet, [])
		focus_group["pos"] = Vector2(x, 0)
		_groups.append(focus_group)
		x += float((focus_group["size"] as Vector2i).x) + GROUP_GAP

	var base_note := ""
	if _res_base != "":
		base_note = " | res:// maps to %s" % _res_base
	if migrated > 0:
		base_note += " | moved %d old .atlas_packer.json into the app data" % migrated
	_status.text = "Scanned %d AtlasTexture(s) across %d source image(s). Root: %s%s | written overrides: %d" % [_entries.size(), _groups.size(), root, base_note, _written_tres.size()]
	if _groups.size() > 1:
		_status.text += "\n%d sheet(s) found. \"Snap Together\" merges them into one." % _groups.size()
	_fit_view()

func _make_group(source_key: String, abs_key: String, items: Array) -> Dictionary:
	# One group per source image: the image itself plus the slices in it.
	var loaded_group := _load_group_texture(source_key)
	var tex: Texture2D = loaded_group["texture"]
	var tex_size: Vector2i = loaded_group["size"]
	if tex_size == Vector2i.ZERO:
		# Fallback: derive size from max region.
		for item in items:
			var r: Rect2i = item["region"]
			tex_size.x = maxi(tex_size.x, r.position.x + r.size.x)
			tex_size.y = maxi(tex_size.y, r.position.y + r.size.y)
	return {
		"image_path": source_key,
		"abs_path": abs_key,
		"texture": tex,
		"size": tex_size,
		"pos": Vector2.ZERO,
		"entries": items,
	}

func _is_under_root(abs_path: String, root: String) -> bool:
	var abs_root := _abs_path(root).simplify_path()
	var dir := abs_path.get_base_dir().simplify_path()
	return dir == abs_root or dir.begins_with(abs_root + "/")

func _group_key(path: String) -> String:
	# One physical image -> one group, whatever path spelling the .tres uses.
	if path == "" or path.begins_with("<embedded"):
		return path
	return _abs_with_base(path, _res_base).simplify_path()

func _load_group_texture(source_key: String) -> Dictionary:
	# Returns {texture, size} for one source image.
	# A file written during this session may not be imported yet (or its
	# imported .ctex may still be the previous version), so prefer the raw
	# file for those; otherwise use the imported texture as usual.
	# When res:// points at another project, load() would look in the wrong
	# place, so the raw file is read directly.
	if _res_base == "" and not _is_fresh_image(source_key) and source_key.begins_with("res://"):
		var loaded := load(source_key)
		if loaded is Texture2D:
			var tex := loaded as Texture2D
			return {"texture": tex, "size": tex.get_size()}
	# Not imported yet (or external project): read the raw file directly.
	var image := _load_raw_image(source_key)
	if image != null:
		return {"texture": ImageTexture.create_from_image(image), "size": image.get_size()}
	return {"texture": null, "size": Vector2i.ZERO}

#endregion

#region 🎨 Canvas drawing

func _fit_view() -> void:
	if _groups.is_empty():
		_zoom = 1.0
		_pan = Vector2(24, 24)
		_canvas.queue_redraw()
		return
	var bounds := _content_bounds()
	var view_size: Vector2 = _canvas.size
	if view_size.x <= 10 or view_size.y <= 10:
		view_size = Vector2(800, 600)
	var zx: float = (view_size.x - PAD * 2.0) / maxf(bounds.size.x, 1.0)
	var zy: float = (view_size.y - PAD * 2.0) / maxf(bounds.size.y, 1.0)
	_zoom = clampf(minf(zx, zy), 0.05, 8.0)
	_pan = - bounds.position * _zoom + Vector2(PAD, PAD)
	_canvas.queue_redraw()

func _content_bounds() -> Rect2:
	var has := false
	var rect := Rect2()
	for group in _groups:
		var pos: Vector2 = group["pos"]
		var group_size: Vector2i = group["size"]
		var r := Rect2(pos, Vector2(group_size))
		rect = r if not has else rect.merge(r)
		has = true
	return rect if has else Rect2(0, 0, 1, 1)

func _draw_checker(rect: Rect2) -> void:
	if _checker_tex == null:
		var img := Image.create_empty(CHECKER_SIZE * 2, CHECKER_SIZE * 2, false, Image.FORMAT_RGBA8)
		img.fill(CHECKER_A)
		img.fill_rect(Rect2i(0, 0, CHECKER_SIZE, CHECKER_SIZE), CHECKER_B)
		img.fill_rect(Rect2i(CHECKER_SIZE, CHECKER_SIZE, CHECKER_SIZE, CHECKER_SIZE), CHECKER_B)
		_checker_tex = ImageTexture.create_from_image(img)
	_canvas.draw_texture_rect(_checker_tex, rect, true)

func _draw_canvas() -> void:
	var font := get_theme_default_font()
	var font_size := get_theme_default_font_size()
	var view_rect := Rect2(Vector2.ZERO, _canvas.size).grow(64.0) # small margin so near-edge labels don't pop
	for gi in _groups.size():
		var group: Dictionary = _groups[gi]
		var pos: Vector2 = group["pos"]
		var group_size: Vector2i = group["size"]
		var rect := Rect2(_to_view(pos), Vector2(group_size) * _zoom)
		_draw_checker(rect)
		var tex: Texture2D = group["texture"]
		if tex != null:
			_canvas.draw_texture_rect(tex, rect, false)
		var border_col := COLOR_GROUP_BORDER
		var border_w := 3.0
		if gi == _target_group_index:
			border_col = Color(1.0, 0.9, 0.2, 0.95)
			border_w = 4.0
		_canvas.draw_rect(rect, border_col, false, border_w)

		var label := "%s  (%d x %d)" % [String(group["image_path"]).get_file(), group_size.x, group_size.y]
		_canvas.draw_string(font, rect.position + Vector2(2, -4), label, HORIZONTAL_ALIGNMENT_LEFT, -1, mini(font_size, 14), COLOR_GROUP_LABEL)

		for item in group["entries"]:
			var idx: int = item["index"]
			var r: Rect2i = item["region"]
			var item_rect := Rect2(_to_view(pos + Vector2(r.position)), Vector2(r.size) * _zoom)
			var on_screen := item_rect.intersects(view_rect)
			var is_sel := _selected.has(idx)
			var is_hover := _hover_indices.has(idx)
			var is_mid: bool = item["is_mid"]
			var fill := COLOR_SLICE_FILL
			var line := COLOR_SLICE_LINE
			var line_w := 1.0
			if is_mid:
				fill = COLOR_MID_FILL
				line = COLOR_MID_LINE
				line_w = 2.0
			if is_sel:
				fill = COLOR_SELECTED_FILL
				line = COLOR_SELECTED_LINE
				line_w = 2.5
			if is_hover:
				line = COLOR_HOVER_LINE
				line_w = 2.5
			_canvas.draw_rect(item_rect, fill, true)
			_canvas.draw_rect(item_rect, line, false, line_w)

			# Only draw labels for on-screen slices (same zoom gate for all, so they appear/disappear together).
			if _zoom >= 0.6 and on_screen:
				var item_name: String = item["name"]
				var max_chars := maxi(4, int(item_rect.size.x / 7.0))
				if item_name.length() > max_chars:
					item_name = item_name.substr(0, max_chars - 1) + "…"

				# Fixed size for stable layout and consistent visibility.
				var label_font_size := 12

				# Color scale: leaf = cool cyan, mid = warm yellow->orange by child count.
				var label_col := Color(0.72, 0.95, 1.0, 0.90)
				if is_mid:
					var t := clampf(float(int(item["children"])) / 8.0, 0.0, 1.0)
					label_col = Color(1.0, 0.92, 0.55, 0.92).lerp(Color(1.0, 0.62, 0.25, 0.96), t)

				# Stable stagger by nesting depth so nested parents don't share a line.
				var depth := int(item.get("label_depth", 1 if is_mid else 0))
				var label_y := 14.0 + float(depth) * 16.0
				var label_pos := item_rect.position + Vector2(2, label_y)
				_canvas.draw_string(font, label_pos, item_name, HORIZONTAL_ALIGNMENT_LEFT, maxf(item_rect.size.x - 4.0, 0.0), label_font_size, label_col)

	# Hover info overlay (all slices under cursor, topmost first).
	if not _hover_indices.is_empty():
		var lines: Array[String] = []
		for n in _hover_indices.size():
			var idx: int = _hover_indices[n]
			if idx < 0 or idx >= _entries.size():
				continue
			var item: Dictionary = _entries[idx]
			var kind := "mid" if bool(item["is_mid"]) else "leaf"
			if n > 0:
				lines.append("---")
			lines.append("%s (%s)" % [item["name"], kind])
			lines.append(String(item["tres_path"]))
			lines.append("region %s  size %s  children %d" % [item["region"], item["size"], item["children"]])
		_draw_info_box("\n".join(lines), font, font_size)

func _draw_info_box(text: String, font: Font, font_size: int) -> void:
	var pad := 8.0
	var lines := text.split("\n")
	var width := 0.0
	for line in lines:
		width = maxf(width, font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x)
	var height := float(lines.size()) * (float(font_size) + 4.0)
	var rect := Rect2(Vector2(10, _canvas.size.y - height - pad * 2 - 10), Vector2(width + pad * 2, height + pad * 2))
	_canvas.draw_rect(rect, Color(0, 0, 0, 0.75), true)
	_canvas.draw_rect(rect, Color(1, 1, 1, 0.2), false, 1.0)
	var y := rect.position.y + pad + float(font_size)
	for line in lines:
		_canvas.draw_string(font, Vector2(rect.position.x + pad, y), line, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color(1, 1, 1, 0.95))
		y += float(font_size) + 4.0

func _to_view(world: Vector2) -> Vector2:
	return world * _zoom + _pan

func _from_view(view: Vector2) -> Vector2:
	return (view - _pan) / maxf(_zoom, 0.001)

#endregion

#region 🕹️ Input

func _on_canvas_gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_zoom_at(mb.position, 1.1)
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_zoom_at(mb.position, 1.0 / 1.1)
		elif mb.button_index == MOUSE_BUTTON_MIDDLE:
			_panning = mb.pressed
			_pan_mouse_origin = mb.position
			_pan_origin = _pan
		elif mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			_handle_click(mb.position, mb.shift_pressed or mb.ctrl_pressed)
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if _panning:
			_pan = _pan_origin + (mm.position - _pan_mouse_origin)
			_canvas.queue_redraw()
		else:
			var new_hovers := _entries_at(mm.position)
			var new_hover := new_hovers[0] if not new_hovers.is_empty() else -1
			if new_hover != _hover_index or new_hovers != _hover_indices:
				_hover_index = new_hover
				_hover_indices = new_hovers
				_canvas.queue_redraw()

func _zoom_at(view_pos: Vector2, factor: float) -> void:
	var old_world := _from_view(view_pos)
	_zoom = clampf(_zoom * factor, 0.05, 16.0)
	_pan = view_pos - old_world * _zoom
	_canvas.queue_redraw()

func _handle_click(view_pos: Vector2, additive: bool) -> void:
	var idx := _entry_at(view_pos)
	if idx >= 0:
		if not additive:
			_selected.clear()
		if additive and _selected.has(idx):
			_selected.erase(idx)
		else:
			_selected[idx] = true
		_status.text = "Selected %d slice(s). Middle-drag pan, wheel zoom. Click empty group area to set Pack target." % _selected.size()
	else:
		# No entry: check if inside any group -> set as target
		var world := _from_view(view_pos)
		var found := -1
		for gi in _groups.size():
			var g: Dictionary = _groups[gi]
			var gpos: Vector2 = g["pos"]
			var gsz: Vector2i = g["size"]
			var grect := Rect2(gpos, Vector2(gsz))
			if grect.has_point(world):
				found = gi
				break
		if found >= 0:
			_target_group_index = found
			_status.text = "Pack target set to: %s (click slices to select, Pack appends into target). Clear with Clear button." % String(_groups[found]["image_path"]).get_file()
		else:
			if not additive:
				_selected.clear()
				_target_group_index = -1
				_status.text = "Selection and Pack target cleared. Click a slice to select, or click inside a group image to set Pack target."
			else:
				_status.text = "Clicked empty space. Click a slice to select, or click inside a group image to set Pack target."
	_canvas.queue_redraw()

func _entry_at(view_pos: Vector2) -> int:
	var hits := _entries_at(view_pos)
	return hits[0] if not hits.is_empty() else -1

func _entries_at(view_pos: Vector2) -> Array[int]:
	# Topmost-drawn (later) first.
	var out: Array[int] = []
	for i in range(_entries.size() - 1, -1, -1):
		var item: Dictionary = _entries[i]
		var group: Dictionary = _groups[item["group_index"]]
		var pos: Vector2 = group["pos"]
		var r: Rect2i = item["region"]
		var rect := Rect2(_to_view(pos + Vector2(r.position)), Vector2(r.size) * _zoom)
		if rect.has_point(view_pos):
			out.append(i)
	return out

#endregion

#region 🔖 Selection

func _on_gutter_changed(value: float) -> void:
	# The gap between sprites: 0 puts them right next to each other, which
	# bleeds under linear filtering. Applies to the next pack.
	_gutter = maxi(0, int(value))

func _on_sheet_width_changed(value: float) -> void:
	# How wide the sheet may grow before it wraps to the next row.
	_sheet_width = maxi(64, int(value))
	if not _applying_preset:
		_mark_size_custom()

func _on_sheet_height_changed(value: float) -> void:
	# How tall the sheet may grow. 0 means it grows as far as it needs.
	_sheet_height = maxi(0, int(value))
	if not _applying_preset:
		_mark_size_custom()

func _fill_size_presets() -> void:
	# The size list is built here, so an older scene file without it still
	# works.
	var preset_button := _ui("%SizePreset") as OptionButton
	if preset_button == null:
		return
	preset_button.clear()
	for preset in SIZE_PRESETS:
		preset_button.add_item(String(preset["label"]))
	preset_button.select(1)

func _on_size_preset_selected(index: int) -> void:
	# One click for a common size, like a 1024 x 1024 atlas.
	if index <= 0 or index >= SIZE_PRESETS.size():
		return
	var preset: Dictionary = SIZE_PRESETS[index]
	_applying_preset = true
	var width: int = int(preset["width"])
	var height: int = int(preset["height"])
	if index == 1:
		# Free: the sheet grows downwards, the width stays as it is.
		height = 0
	if width > 0:
		_sheet_width = width
		var width_box := _ui("%SheetWidth") as SpinBox
		if width_box != null:
			width_box.value = width
	if index == 1 or height > 0:
		_sheet_height = height
		var height_box := _ui("%SheetHeight") as SpinBox
		if height_box != null:
			height_box.value = height
	_applying_preset = false
	_status.text = "Sheet size: %s" % _size_label()

func _mark_size_custom() -> void:
	# The width or the height was changed by hand, so the preset no longer
	# says what is going to happen.
	var preset_button := _ui("%SizePreset") as OptionButton
	if preset_button != null and preset_button.selected != 0:
		preset_button.select(0)

func _size_label() -> String:
	if _sheet_height <= 0:
		return "%d px wide (grows down)" % _sheet_width
	return "%d x %d" % [_sheet_width, _sheet_height]

func _on_output_mode_selected(index: int) -> void:
	_output_mode = index
	_status.text = "Pack Images will write: %s" % _output_mode_label()

func _output_mode_label() -> String:
	var button := %OutputMode as OptionButton
	if button == null or _output_mode < 0 or _output_mode >= button.item_count:
		return "?"
	return button.get_item_text(_output_mode)

func _select_all() -> void:
	# Handy for the in-project flow: repoint every slice of a folder at a new
	# atlas without clicking 100 slices one by one.
	for i in _entries.size():
		_selected[i] = true
	_status.text = "Selected %d slice(s). Press Pack to write them into a new atlas." % _selected.size()
	_canvas.queue_redraw()

func _clear_selection() -> void:
	_selected.clear()
	_target_group_index = -1
	_status.text = "Selection and Pack target cleared."
	_canvas.queue_redraw()

func _selected_entries() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for key in _selected.keys():
		var idx := int(key)
		if idx >= 0 and idx < _entries.size():
			out.append(_entries[idx])
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a["index"]) < int(b["index"]))
	return out

#endregion

#region ✂️ Unpack

func _unpack_selected() -> void:
	var items := _selected_entries()
	if items.is_empty():
		_status.text = "Unpack: nothing selected."
		return

	var wrote := 0
	for item in items:
		var tres_path: String = item["tres_path"]
		var tres_uid := _uid_for_path(tres_path)
		var source_path: String = item["source_image_path"]
		var region: Rect2i = item["region"]
		var source_image := _load_image(source_path)
		if source_image == null:
			_status.text = "Unpack: missing source image %s" % source_path
			return
		if not _region_fits(source_image, region):
			_status.text = "Unpack: region %s outside %s for %s" % [region, source_path, tres_path]
			return
		var piece := source_image.get_region(region)
		var out_dir := source_path.get_base_dir()
		var out_name := String(item["name"])
		var out_path := out_dir.path_join("%s.webp" % out_name)
		# Avoid overwriting the source atlas image (e.g. a whole-sheet slice
		# named the same as its atlas). Also disambiguate same-named slices.
		var out_abs := _abs_path(out_path)
		var source_abs := _abs_path(source_path)
		if out_abs == source_abs:
			out_path = out_dir.path_join("%s_%s.webp" % [out_name, String(item["index"])])
			out_abs = _abs_path(out_path)
		if FileAccess.file_exists(out_abs):
			var conflict := false
			for other in items:
				if other != item and String(other["name"]) == out_name:
					conflict = true
					break
			if conflict:
				out_path = out_dir.path_join("%s_%s.webp" % [out_name, String(item["index"])])
		var save_err := piece.save_webp(_abs_path(out_path), false, 1.0)
		if save_err != OK:
			_status.text = "Unpack: could not save %s (%s)" % [out_path, error_string(save_err)]
			return
		_forge_import(_abs_path(out_path), out_path, source_path)
		var tex_uid := _uid_or_empty(out_path)
		var tres_text := _make_atlas_tres(tres_uid, tex_uid, out_path, Rect2i(Vector2i.ZERO, region.size))
		if _write_text_file(tres_path, tres_text):
			wrote += 1
		_mark_written_image(out_path)
		print("Unpack: %s -> %s" % [tres_path, out_path])

	var focus_dir := String(items[0]["source_image_path"]).get_base_dir()
	call_deferred("_refresh_after_write", "Unpack: processed %d slice(s), rewrote %d .tres file(s)." % [items.size(), wrote], focus_dir)

#endregion

#region 📦 Pack

func _on_pack_pressed() -> void:
	_pack_folder_files.clear()
	var items := _selected_entries()
	if items.is_empty():
		_status.text = "Pack: nothing selected."
		return
	if _target_group_index >= 0 and _target_group_index < _groups.size():
		var target_path: String = String(_groups[_target_group_index]["image_path"])
		_status.text = "Packing into target group: %s ..." % target_path.get_file()
		_pack_selected(target_path)
		return
	var default_path := _default_pack_path()
	if DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE):
		DisplayServer.file_dialog_show("Pack Selected Atlas", default_path.get_base_dir(), PACK_FILE_NAME, false, DisplayServer.FILE_DIALOG_MODE_SAVE_FILE, PackedStringArray(["*.webp ; WebP Image"]), _on_native_pack_file_selected)
		return
	_pack_dialog.current_path = default_path
	_pack_dialog.popup_centered()

func _on_native_pack_file_selected(status: bool, selected_paths: PackedStringArray, _selected_filter_index: int) -> void:
	if not status or selected_paths.is_empty():
		_pack_folder_files.clear()
		return
	_on_pack_file_selected(selected_paths[0])

func _on_pack_file_selected(out_path: String) -> void:
	if not out_path.begins_with("res://"):
		var localized := ProjectSettings.localize_path(out_path)
		if localized.begins_with("res://"):
			out_path = localized
	if not _pack_folder_files.is_empty():
		var files := _pack_folder_files.duplicate()
		_pack_folder_files.clear()
		_pack_images(files, out_path)
		return
	_pack_selected(out_path)

func _on_pack_dialog_canceled() -> void:
	_pack_folder_files.clear()

func _on_pack_folder_pressed() -> void:
	_pack_folder_files.clear()
	var start_dir := _root_input.text.strip_edges()
	if start_dir == "":
		start_dir = _scan_root_dir()
	if start_dir == "":
		start_dir = _abs_path("res://")
	var abs_start := _abs_path(start_dir)
	if DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE):
		DisplayServer.file_dialog_show("Pack Images", abs_start, "", false, DisplayServer.FILE_DIALOG_MODE_OPEN_FILES, PackedStringArray(["*.png,*.webp,*.jpg,*.jpeg,*.bmp ; Images"]), _on_native_pack_images_selected)
		return
	if DirAccess.dir_exists_absolute(abs_start):
		_pack_images_dialog.current_dir = abs_start
	_pack_images_dialog.popup_centered()

func _on_native_pack_images_selected(status: bool, selected_paths: PackedStringArray, _selected_filter_index: int) -> void:
	if not status or selected_paths.is_empty():
		return
	_on_pack_folder_files_selected(selected_paths)

func _on_pack_folder_files_selected(paths: PackedStringArray) -> void:
	var files: Array[String] = []
	for p in paths:
		var s := String(p).strip_edges()
		if s != "":
			files.append(s)
	if files.is_empty():
		return
	# Remember selected files; ask where to save the atlas sheet.
	_ask_pack_images_output(files)

func _pack_images(image_paths: Array[String], out_path: String) -> void:
	# Pack loose images into one sheet and give every image its own
	# AtlasTexture .tres pointing into that sheet.
	var abs_out := _abs_path(out_path).simplify_path()

	# --- 1. work out what actually goes into the sheet --------------------
	var filtered: Array[String] = []
	var seen: Dictionary = {}
	var skipped_sheets := 0
	var allowed := {"png": true, "webp": true, "jpg": true, "jpeg": true, "bmp": true}
	for p in image_paths:
		var abs_p := _abs_path(p).simplify_path()
		if abs_p == abs_out:
			continue # the sheet we are about to write
		if seen.has(abs_p):
			continue # the same file listed twice
		seen[abs_p] = true
		if not FileAccess.file_exists(abs_p):
			continue
		if not allowed.has(abs_p.get_extension().to_lower()):
			continue
		if _is_generated_sheet(abs_p):
			# A sheet this tool produced earlier. Packing it again would copy
			# every sprite it already holds into the new sheet, one more row
			# per run, so it is never used as input.
			skipped_sheets += 1
			continue
		filtered.append(abs_p)
	if filtered.is_empty():
		_status.text = "Pack Images: no images selected/found."
		return
	filtered.sort()

	# --- 2. where the result goes ----------------------------------------
	# The atlas and its slice resources form one bundle in the folder the
	# atlas was saved to. The folder the source images live in is never
	# written to, so packing a folder of loose images cannot disturb it.
	var dest_dir := abs_out.get_base_dir().simplify_path()
	var dest_base := _resolve_res_base(dest_dir)
	var source_dir := filtered[0].get_base_dir()

	# --- 3. load the pixels ----------------------------------------------
	var packed_items: Array[Dictionary] = []
	for img_path in filtered:
		var image := _load_raw_image(img_path)
		if image == null:
			_status.text = "Pack Images: could not read image %s" % img_path
			return
		packed_items.append({
			"item_index": packed_items.size(),
			"entries": [],
			"name": img_path.get_file().get_basename(),
			"source_path": img_path,
			"source_abs": img_path,
			"image": image,
			"size": image.get_size(),
		})

	if _output_mode == OutputMode.SEPARATE_IMAGES:
		# Separation mode: no atlas at all, every image on its own.
		var written := _write_separate_images(packed_items, dest_dir)
		var sep_msg := "Pack Images: wrote %d separate image(s) to %s. No atlas, no slice resources." % [written, dest_dir]
		call_deferred("_refresh_after_write", sep_msg, dest_dir)
		print(sep_msg)
		return

	# --- 4. build and save the sheet(s) ----------------------------------
	var plan := _layout_rows(_shelf_rows(packed_items, _sheet_width), _sheet_height, 0, false)
	var result := _write_sheet_set(plan, abs_out, null, source_dir)
	if not result["ok"]:
		_status.text = "Pack Images: %s" % result["error"]
		return
	var sheet_paths: Array = result["sheets"]
	var sheet_of: Dictionary = result["sheet_of"]
	var rects: Dictionary = result["rects"]

	for sheet_abs in sheet_paths:
		var atlas_res_path := _res_path_for(String(sheet_abs), dest_base)
		if ProjectSettings.localize_path(String(sheet_abs)).begins_with("res://"):
			_forge_import(String(sheet_abs), atlas_res_path, String(packed_items[0]["source_path"]))

	# --- 5. the slice resources -----------------------------------------
	var wrote := 0
	var skipped := 0
	var skipped_atlases: Array[String] = []
	var used_names: Dictionary = {}
	match _output_mode:
		OutputMode.ATLAS_ONLY:
			pass # the atlas image is the whole output
		OutputMode.SPRITE_FRAMES:
			# One file that holds every slice as a frame.
			wrote = _write_sprite_frames(packed_items, result, abs_out, dest_dir, dest_base)
		_:
			# One AtlasTexture .tres per image, next to the atlas.
			for i in packed_items.size():
				var item: Dictionary = packed_items[i]
				var dst: Rect2i = rects[i]
				var sheet_abs := String(sheet_paths[int(sheet_of[i])])
				var source_abs := String(item["source_abs"]).simplify_path()
				var tres_path := dest_dir.path_join("%s.tres" % _unique_name(String(item["name"]), used_names))
				var conflict := _tres_conflict_reason(tres_path, source_abs, abs_out, dest_base)
				if conflict != "":
					skipped += 1
					if not skipped_atlases.has(conflict):
						skipped_atlases.append(conflict)
					continue
				var tres_res_path := _res_path_for(tres_path, dest_base)
				var tres_uid := _uid_for_path(tres_res_path)
				if tres_uid == "":
					tres_uid = _uid_from_tres_text(tres_path)
				var atlas_res_path := _res_path_for(sheet_abs, dest_base)
				var tex_uid := _uid_or_empty(atlas_res_path)
				if tex_uid == "":
					tex_uid = _uid_or_empty(sheet_abs)
				var tres_text := _make_atlas_tres(tres_uid, tex_uid, atlas_res_path, dst)
				if _write_text_file(tres_path, tres_text):
					wrote += 1

	var names: Array[String] = []
	var sizes: Array = result["sizes"]
	for i in sheet_paths.size():
		var sz: Vector2i = sizes[i]
		names.append("%s (%dx%d)" % [String(sheet_paths[i]).get_file(), sz.x, sz.y])

	var msg := ""
	match _output_mode:
		OutputMode.ATLAS_ONLY:
			msg = "Pack Images: packed %d image(s) -> %s. No slice resources." % [packed_items.size(), ", ".join(names)]
		OutputMode.SPRITE_FRAMES:
			msg = "Pack Images: packed %d image(s) -> %s, wrote one SpriteFrames file with %d frame(s)." % [packed_items.size(), ", ".join(names), packed_items.size()]
		_:

			msg = "Pack Images: packed %d image(s) -> %s, wrote %d .tres file(s) in %s." % [packed_items.size(), ", ".join(names), wrote, dest_dir]
	if skipped_sheets > 0:
		msg += " Skipped %d sheet(s) this tool had packed before (packing them again would copy the sprites into the new sheet)." % skipped_sheets
	if skipped > 0:
		msg += " Left %d existing .tres file(s) alone (%s)." % [skipped, ", ".join(skipped_atlases.slice(0, 3))]
	msg += "\nThe folder the images came from was not touched. The original images were kept: delete them yourself if you want the sheet to be the only copy."
	call_deferred("_refresh_after_write", msg, dest_dir)
	print(msg)

func _unique_name(base_name: String, used: Dictionary) -> String:
	# Two images from different folders can share a name. The .tres files all
	# live in one folder now, so one of them needs a suffix.
	var name := base_name
	var n := 2
	while used.has(name):
		name = "%s_%d" % [base_name, n]
		n += 1
	used[name] = true
	return name

func _write_separate_images(items: Array[Dictionary], dest_dir: String) -> int:
	# Separation mode: every image on its own, no atlas and no slice
	# resources. Useful to normalise a folder of loose images into one
	# format without combining them.
	if not DirAccess.dir_exists_absolute(dest_dir):
		DirAccess.make_dir_recursive_absolute(dest_dir)
	var used_names: Dictionary = {}
	var wrote := 0
	for item in items:
		var img: Image = item["image"]
		var out_path := dest_dir.path_join("%s.webp" % _unique_name(String(item["name"]), used_names))
		if img.save_webp(out_path, false, 1.0) != OK:
			continue
		_mark_written_image(out_path)
		wrote += 1
	return wrote

func _write_sprite_frames(items: Array[Dictionary], result: Dictionary, sheet_abs: String, dest_dir: String, dest_base: String) -> int:
	# One SpriteFrames file that holds every slice as a frame. The sheets are
	# referenced once each; Godot stores a frame that is a region of a texture
	# as an AtlasTexture, so the regions live inline in this one file.
	var sheet_paths: Array = result["sheets"]
	var sheet_of: Dictionary = result["sheet_of"]
	var rects: Dictionary = result["rects"]
	var sheet_res: Array = []
	var sheet_uids: Array = []
	for path in sheet_paths:
		var res_path := _res_path_for(String(path), dest_base)
		sheet_res.append(res_path)
		sheet_uids.append(_uid_or_empty(res_path))
	var frames: Array[Dictionary] = []
	for i in items.size():
		frames.append({"name": String(items[i]["name"]), "rect": rects[i], "sheet": sheet_of[i]})
	var tres_path := dest_dir.path_join("%s.tres" % String(sheet_abs).get_file().get_basename())
	var tres_res_path := _res_path_for(tres_path, dest_base)
	var tres_uid := _uid_for_path(tres_res_path)
	if tres_uid == "":
		tres_uid = _uid_from_tres_text(tres_path)
	var text := _make_sprite_frames_tres(tres_uid, sheet_res, sheet_uids, frames)
	if _write_text_file(tres_path, text):
		return 1
	return 0

func _make_sprite_frames_tres(tres_uid: String, sheet_res_paths: Array, sheet_uids: Array, frames: Array[Dictionary]) -> String:
	var parts: Array[String] = []
	parts.append('[gd_resource type="SpriteFrames" load_steps=%d format=3' % (frames.size() + sheet_res_paths.size() + 2))
	if tres_uid != "":
		parts.append(' uid="%s"' % tres_uid)
	parts.append("]\n\n")
	for s in sheet_res_paths.size():
		var uid := ""
		if s < sheet_uids.size():
			uid = String(sheet_uids[s])
		if uid != "":
			parts.append('[ext_resource type="Texture2D" uid="%s" path="%s" id="%d_sheet"]\n' % [uid, sheet_res_paths[s], s + 1])
		else:
			parts.append('[ext_resource type="Texture2D" path="%s" id="%d_sheet"]\n' % [sheet_res_paths[s], s + 1])
	parts.append("\n")
	var frame_refs: Array[String] = []
	for i in frames.size():
		var frame: Dictionary = frames[i]
		var sub_id := "AtlasTexture_%d" % i
		var r: Rect2i = frame["rect"]
		var sheet_index := int(frame["sheet"])
		parts.append('[sub_resource type="AtlasTexture" id="%s"]\n' % sub_id)
		parts.append('resource_name = "%s"\n' % String(frame["name"]))
		parts.append('atlas = ExtResource("%d_sheet")\n' % (sheet_index + 1))
		parts.append('region = Rect2(%d, %d, %d, %d)\n\n' % [r.position.x, r.position.y, r.size.x, r.size.y])
		frame_refs.append('{\n"duration": 1.0,\n"texture": SubResource("%s")\n}' % sub_id)
	parts.append("[resource]\n")
	parts.append('animations = [{\n"frames": [%s],\n"loop": true,\n"name": &"default",\n"speed": 5.0\n}]\n' % ",\n".join(frame_refs))
	return "".join(parts)

func _tres_conflict_reason(tres_path: String, source_abs: String, sheet_abs: String, pack_base: String) -> String:
	# "" when the .tres may be rewritten, otherwise the reason it was left
	# alone. A .tres that belongs to a different texture must not be
	# overwritten. Our own .tres (pointing at this image, at the sheet we are
	# writing, or at an earlier sheet this tool produced) is fair game: that
	# is how a re-pack keeps the slice resources pointing at the current sheet.
	var existing := _read_text(tres_path)
	if existing == "":
		return ""
	if not existing.begins_with('[gd_resource type="AtlasTexture"'):
		return "not AtlasTexture resources"
	var ref := _parse_ext_resource_ref(existing, "atlas")
	if ref == "":
		return ""
	var ref_abs := _abs_with_base(ref, pack_base).simplify_path()
	if ref_abs == source_abs or ref_abs == sheet_abs:
		return ""
	if _is_generated_sheet(ref_abs):
		return ""
	return "point into " + ref

func _default_pack_path() -> String:
	# Save next to the folder being scanned, not next to the executable: in a
	# standalone build res:// is the app folder, which is usually not writable.
	var base := _scan_root_dir()
	if base == "":
		base = OS.get_user_data_dir()
	if base.begins_with("res://"):
		base = _abs_path(base)
	return base.path_join(PACK_FILE_NAME)

func _scan_root_dir() -> String:
	var root := _root_input.text.strip_edges()
	if root == "":
		return ""
	if root.begins_with("res://"):
		return _res_base if _res_base != "" else ProjectSettings.globalize_path("res://")
	return root

func _pack_selected(out_path: String) -> void:
	var entries := _selected_entries()
	if entries.is_empty():
		_status.text = "Pack: nothing selected."
		return
	out_path = out_path.strip_edges()
	if out_path == "":
		out_path = DEFAULT_PACK_OUTPUT
	var abs_out := _abs_path(out_path).simplify_path()

	# Load the pixels. Slices that show the same part of the same image are
	# copied once and share one spot on the sheet.
	var packed_items := _build_pixel_items(entries)
	if packed_items.is_empty():
		return

	# Packing into an existing group sheet (attach-back anchor)?
	var target_group := _group_for_path(abs_out)
	var existing: Image = null
	var base_y := 0
	var max_w := _sheet_width
	if not target_group.is_empty():
		var old_image := _load_image(String(target_group.get("image_path", out_path)))
		if old_image != null:
			existing = old_image.duplicate()
			# Keep a gutter between the old content and the new block, so the
			# two cannot bleed into each other.
			base_y = existing.get_height() + _gutter
			max_w = maxi(existing.get_width(), _sheet_width)
		else:
			var sz: Vector2i = target_group.get("size", Vector2i(_sheet_width, _sheet_width))
			existing = Image.create_empty(maxi(sz.x, _sheet_width), maxi(sz.y, 1), false, Image.FORMAT_RGBA8)
			existing.fill(Color(0, 0, 0, 0))
			max_w = maxi(sz.x, _sheet_width)

	var plan := _layout_rows(_shelf_rows(packed_items, max_w), _sheet_height, base_y, existing != null)
	var result := _write_sheet_set(plan, abs_out, existing)
	if not result["ok"]:
		_status.text = "Pack: %s" % result["error"]
		return
	var sheet_paths: Array = result["sheets"]
	var sheet_of: Dictionary = result["sheet_of"]
	var rects: Dictionary = result["rects"]

	# Forge the import sidecar so Godot knows the new sheet without a manual
	# reimport.
	var first_source := String(packed_items[0]["source_path"])
	for sheet_abs in sheet_paths:
		var atlas_res_path := _res_path_for(String(sheet_abs), _res_base)
		if ProjectSettings.localize_path(String(sheet_abs)).begins_with("res://"):
			_forge_import(String(sheet_abs), atlas_res_path, first_source)

	var wrote := 0
	for i in packed_items.size():
		var item: Dictionary = packed_items[i]
		var sheet_abs := String(sheet_paths[int(sheet_of[i])])
		var region: Rect2i = rects[i]
		for entry in item["entries"]:
			if _write_slice_tres(entry, sheet_abs, region):
				wrote += 1

	var names: Array[String] = []
	var sizes: Array = result["sizes"]
	for i in sheet_paths.size():
		var sz: Vector2i = sizes[i]
		names.append("%s (%dx%d)" % [String(sheet_paths[i]).get_file(), sz.x, sz.y])
	var msg := "Pack: wrote %s, rewrote %d/%d .tres file(s)." % [", ".join(names), wrote, entries.size()]
	# The next scan looks at the folder that holds the slice resources, so
	# they are found again and the sheet they point at can be a target again.
	call_deferred("_refresh_after_write", msg, _entries_focus_dir(entries))
	print(msg)

func _group_for_path(abs_path: String) -> Dictionary:
	for g in _groups:
		if String(g.get("abs_path", "")) == abs_path:
			return g
	return {}

func _shelf_rows(items: Array, max_width: int) -> Array:
	# Splits the items into rows: a row is filled from left to right until the
	# next sprite does not fit any more, then the next row starts below it.
	# The gutter keeps a transparent gap between two sprites so that linear
	# filtering cannot bleed one sprite into the next.
	var rows: Array = []
	var row_items: Array = []
	var row_rects: Array = []
	var x := 0
	var height := 0
	for item in items:
		var item_size: Vector2i = item["size"]
		var w: int = maxi(item_size.x, 1)
		var h: int = maxi(item_size.y, 1)
		if x > 0 and x + w > max_width:
			rows.append({"items": row_items, "rects": row_rects, "height": height})
			row_items = []
			row_rects = []
			x = 0
			height = 0
		elif x > 0:
			x += _gutter
		row_items.append(item)
		row_rects.append(Rect2i(x, 0, w, h))
		x += w
		height = maxi(height, h)
	if not row_items.is_empty():
		rows.append({"items": row_items, "rects": row_rects, "height": height})
	return rows

func _layout_rows(rows: Array, max_height: int, start_y: int, first_sheet_has_content: bool) -> Array:
	# Stacks the rows into sheets. One entry per sheet:
	#   items - the items that land on that sheet
	#   rects - where they sit on that sheet
	#   size  - how big that sheet gets
	#
	# With a maximum height the rows are split over as many sheets as needed,
	# so a 1024 x 1024 atlas stays 1024 x 1024 and whatever does not fit goes
	# into the next sheet.
	var sheets: Array = []
	var sheet_items: Array = []
	var sheet_rects: Array = []
	var sheet_width := 0
	var content_top := start_y
	var y := start_y
	for row in rows:
		var row_height: int = row["height"]
		var fits := max_height <= 0 or (y + row_height) <= max_height
		if not fits and (not sheet_items.is_empty() or first_sheet_has_content):
			# This row does not fit: close the sheet and start a new one.
			sheets.append({"items": sheet_items, "rects": sheet_rects, "size": Vector2i(sheet_width, maxi(0, y - _gutter - content_top))})
			sheet_items = []
			sheet_rects = []
			sheet_width = 0
			content_top = 0
			y = 0
		var row_item_list: Array = row["items"]
		var row_rect_list: Array = row["rects"]
		for j in row_item_list.size():
			var item: Dictionary = row_item_list[j]
			var r: Rect2i = row_rect_list[j]
			sheet_rects.append(Rect2i(r.position.x, y + r.position.y, r.size.x, r.size.y))
			sheet_items.append(item)
			sheet_width = maxi(sheet_width, r.position.x + r.size.x)
		y += row_height + _gutter
	if not sheet_items.is_empty() or first_sheet_has_content:
		sheets.append({"items": sheet_items, "rects": sheet_rects, "size": Vector2i(sheet_width, maxi(0, y - _gutter - content_top))})
	return sheets

func _build_pixel_items(entries: Array[Dictionary]) -> Array[Dictionary]:
	# Turns slices into the pictures that go onto a sheet. Two slices that show
	# the same part of the same image are the same pixels, so they are copied
	# once and both .tres files point at that one copy.
	var items: Array[Dictionary] = []
	var index: Dictionary = {}
	for entry in entries:
		var source_path: String = entry["source_image_path"]
		var region: Rect2i = entry["region"]
		var source_abs := _abs_path(source_path).simplify_path()
		var key := "%s|%d,%d,%d,%d" % [source_abs, region.position.x, region.position.y, region.size.x, region.size.y]
		if index.has(key):
			var same: Dictionary = items[int(index[key])]
			(same["entries"] as Array).append(entry)
			continue
		var image := _load_image(source_path)
		if image == null:
			_status.text = "Pack: missing source image %s" % source_path
			return []
		if not _region_fits(image, region):
			_status.text = "Pack: region %s outside %s for %s" % [region, source_path, entry["tres_path"]]
			return []
		var item := {
			"item_index": items.size(),
			"entries": [entry],
			"source_path": source_path,
			"source_abs": source_abs,
			"region": region,
			"image": image.get_region(region),
			"size": region.size,
			"name": String(entry["name"]),
		}
		index[key] = items.size()
		items.append(item)
	return items

func _write_sheet_set(sheets: Array, base_abs: String, existing: Image = null, source_dir: String = "") -> Dictionary:
	# Writes the planned sheets and remembers where every item ended up.
	# Returns {ok, error, sheets, sheet_of, rects, sizes}.
	var sheet_paths: Array[String] = []
	var sheet_of: Dictionary = {}
	var rects: Dictionary = {}
	var sizes: Array = []
	for s in sheets.size():
		var sheet: Dictionary = sheets[s]
		var sheet_items: Array = sheet["items"]
		var sheet_rects: Array = sheet["rects"]
		var abs_path := base_abs if s == 0 else _numbered_sheet_path(base_abs, s)
		var canvas: Image = existing if (s == 0 and existing != null) else null
		var needed := Vector2i.ZERO
		for r in sheet_rects:
			var rr: Rect2i = r
			needed.x = maxi(needed.x, rr.end.x)
			needed.y = maxi(needed.y, rr.end.y)
		if canvas == null:
			if sheet_items.is_empty():
				# Nothing lands on this sheet, so there is nothing to write.
				sheet_paths.append(abs_path)
				sizes.append(Vector2i.ZERO)
				continue
			var planned: Vector2i = sheet["size"]
			var size := Vector2i(maxi(maxi(planned.x, needed.x), 1), maxi(maxi(planned.y, needed.y), 1))
			canvas = Image.create_empty(size.x, size.y, false, Image.FORMAT_RGBA8)
			canvas.fill(Color(0, 0, 0, 0))
		else:
			var old_size := canvas.get_size()
			var want := Vector2i(maxi(old_size.x, needed.x), maxi(old_size.y, needed.y))
			if want != old_size:
				var grown := Image.create_empty(want.x, want.y, false, Image.FORMAT_RGBA8)
				grown.fill(Color(0, 0, 0, 0))
				grown.blit_rect(canvas, Rect2i(Vector2i.ZERO, old_size), Vector2i.ZERO)
				canvas = grown
		for j in sheet_items.size():
			var item: Dictionary = sheet_items[j]
			var dst: Rect2i = sheet_rects[j]
			var img: Image = item["image"]
			canvas.blit_rect(img, Rect2i(Vector2i.ZERO, img.get_size()), dst.position)
			sheet_of[int(item["item_index"])] = s
			rects[int(item["item_index"])] = dst
		var out_dir := abs_path.get_base_dir()
		if not DirAccess.dir_exists_absolute(out_dir):
			DirAccess.make_dir_recursive_absolute(out_dir)
		var save_err := canvas.save_webp(abs_path, false, 1.0)
		if save_err != OK:
			return {"ok": false, "error": "could not save %s (%s)" % [abs_path, error_string(save_err)]}
		_mark_written_image(abs_path)
		_register_generated_sheet(abs_path, source_dir)
		sheet_paths.append(abs_path)
		sizes.append(canvas.get_size())
	if not sheet_paths.is_empty():
		_focus_sheet = sheet_paths[0]
	return {"ok": true, "error": "", "sheets": sheet_paths, "sheet_of": sheet_of, "rects": rects, "sizes": sizes}

func _write_slice_tres(entry: Dictionary, sheet_abs: String, region: Rect2i) -> bool:
	# Points one .tres at a sheet, with the region the slice landed in.
	var tres_path: String = entry["tres_path"]
	var tres_uid := _uid_for_path(tres_path)
	if tres_uid == "":
		tres_uid = _uid_from_tres_text(tres_path)
	var atlas_res := _res_path_for(sheet_abs, _res_base)
	var atlas_uid := _uid_or_empty(atlas_res)
	if atlas_uid == "":
		atlas_uid = _uid_or_empty(sheet_abs)
	var text := _make_atlas_tres(tres_uid, atlas_uid, atlas_res, region)
	return _write_text_file(tres_path, text)

func _numbered_sheet_path(base_abs: String, sheet_index: int) -> String:
	# The second, third, ... sheet of a set: Packed.webp becomes Packed_2.webp.
	# When the first sheet is already numbered (Atlas_2.webp) the counting
	# simply goes on: Atlas_3.webp, Atlas_4.webp.
	var dir_path := base_abs.get_base_dir()
	var file_name := base_abs.get_file()
	var base := file_name.get_basename()
	var ext := file_name.get_extension()
	var number := sheet_index + 1
	var m := RegEx.create_from_string("^(.*)_(\\d+)$").search(base)
	if m != null:
		base = m.get_string(1)
		number = int(m.get_string(2)) + sheet_index
	var suffix := "" if ext == "" else "." + ext
	return dir_path.path_join("%s_%d%s" % [base, number, suffix])

func _free_sheet_path(dir_path: String, base_name: String) -> String:
	# A file name that is not taken yet, next to the sheet it replaces.
	var number := 1
	while number < 1000:
		var candidate: String = dir_path.path_join("%s.webp" % base_name) if number == 1 else dir_path.path_join("%s_%d.webp" % [base_name, number])
		if not FileAccess.file_exists(candidate):
			return candidate
		number += 1
	return dir_path.path_join("%s_%d.webp" % [base_name, number])

#endregion

#region 📄 .tres reading

func _read_atlas_entry(path: String) -> Dictionary:
	# Prefer on-disk text parsing so a just-written .tres is seen immediately
	# (ResourceLoader may be cached or fail when new image deps aren't imported yet).
	var entry := _read_atlas_entry_from_text(path)
	if not entry.is_empty():
		return entry
	# Fallback: ResourceLoader (current project only). Skip non-AtlasTexture files.
	var text := _get_tres_text(path)
	if _res_base != "" or text == "" or not text.begins_with('[gd_resource type="AtlasTexture"'):
		return {}
	var res := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	var at: AtlasTexture = res as AtlasTexture if res is AtlasTexture else null
	if at == null or at.atlas == null:
		return {}
	var root_tex := at.atlas
	var region := Rect2i(at.region.position, at.region.size)
	var guard := 0
	while root_tex is AtlasTexture and guard < 16:
		var parent := root_tex as AtlasTexture
		region.position += Vector2i(parent.region.position)
		if region.size.x <= 0 or region.size.y <= 0:
			region.size = Vector2i(parent.region.size)
		root_tex = parent.atlas
		guard += 1
	if root_tex == null:
		return {}
	var source_path := String(root_tex.resource_path)
	if source_path == "":
		source_path = "<embedded:%s>" % path
	return _make_entry(path, source_path, region, String((at.atlas as Resource).resource_path) if at.atlas is Resource else "")

func _read_atlas_entry_from_text(path: String) -> Dictionary:
	var text := _get_tres_text(path)
	if text == "" or not text.begins_with("[gd_resource type=\"AtlasTexture\""):
		return {}
	var region := _parse_rect2i(text, "region")
	var atlas_ref := _parse_ext_resource_ref(text, "atlas")
	if atlas_ref == "":
		return {}
	var source_path := atlas_ref
	var parent_path := atlas_ref
	var guard := 0
	while source_path.ends_with(".tres") and guard < 16:
		var parent_text := _get_tres_text(source_path)
		if parent_text == "" or not parent_text.contains("type=\"AtlasTexture\""):
			break
		var parent_region := _parse_rect2i(parent_text, "region")
		region.position += parent_region.position
		if region.size.x <= 0 or region.size.y <= 0:
			region.size = parent_region.size
		var next_ref := _parse_ext_resource_ref(parent_text, "atlas")
		if next_ref == "" or next_ref == source_path:
			break
		source_path = next_ref
		guard += 1
	return _make_entry(path, source_path, region, parent_path)

func _make_entry(path: String, source_path: String, region: Rect2i, parent_path: String) -> Dictionary:
	# Single place that builds an entry, so the text reader and the
	# ResourceLoader fallback always produce the same shape.
	return {
		"tres_path": path,
		"tres_uid": _uid_for_path(path),
		"name": path.get_file().get_basename(),
		"source_image_path": source_path,
		"region": region,
		"size": region.size,
		"is_mid": false,
		"children": 0,
		"parent_path": parent_path,
	}

func _parse_rect2i(text: String, key: String) -> Rect2i:
	# Anchor on a line start so "margin_region = Rect2(" cannot match "region".
	var needle := "\n" + key + " = Rect2("
	var pos := text.find(needle)
	if pos < 0:
		needle = "\n" + key + "=Rect2("
		pos = text.find(needle)
	if pos < 0:
		return Rect2i()
	var start := pos + needle.length()
	var end := text.find(")", start)
	if end < 0:
		return Rect2i()
	var parts := text.substr(start, end - start).split(",")
	if parts.size() < 4:
		return Rect2i()
	return Rect2i(int(float(parts[0].strip_edges())), int(float(parts[1].strip_edges())), int(float(parts[2].strip_edges())), int(float(parts[3].strip_edges())))

func _parse_ext_resource_ref(text: String, prop_name: String) -> String:
	# Anchor on a line start so only a real property assignment is matched.
	var needle := "\n" + prop_name + " = ExtResource(\""
	var pos := text.find(needle)
	if pos < 0:
		# try without spaces
		needle = "\n" + prop_name + "=ExtResource(\""
		pos = text.find(needle)
	if pos < 0:
		return ""
	var start := pos + needle.length()
	var end := text.find("\"", start)
	if end < 0:
		return ""
	var ref_id := text.substr(start, end - start)

	# Find ext_resource line containing this id.
	for line in text.split("\n"):
		if not line.begins_with("[ext_resource"):
			continue
		if not line.contains('id="%s"' % ref_id):
			continue
		var path_needle := 'path="'
		var p := line.find(path_needle)
		if p < 0:
			continue
		var ps := p + path_needle.length()
		var pe := line.find('"', ps)
		if pe < 0:
			continue
		return line.substr(ps, pe - ps)
	return ""

func _list_tres_files(root: String) -> Array[String]:
	var out: Array[String] = []
	_walk_tres(root, out)
	out.sort()
	return out

func _walk_tres(path: String, out: Array[String]) -> void:
	# Accept res:// paths and filesystem paths.
	if FileAccess.file_exists(_abs_path(path)) and path.ends_with(".tres"):
		out.append(path)
		return
	var dir := DirAccess.open(_abs_path(path))
	if dir == null:
		return
	dir.list_dir_begin()
	var entry_name := dir.get_next()
	while entry_name != "":
		if entry_name.begins_with("."):
			entry_name = dir.get_next()
			continue
		var child := path.path_join(entry_name) if not path.ends_with("/") else path + entry_name
		if dir.current_is_dir():
			_walk_tres(child, out)
		elif entry_name.ends_with(".tres"):
			out.append(child)
		entry_name = dir.get_next()
	dir.list_dir_end()

#endregion

#region 💾 File IO

func _resolve_res_base(root: String) -> String:
	# Decide what res:// means for the folder we are scanning.
	#  - scanning inside the project this tool runs in  -> "" (use the engine's res://)
	#  - scanning another Godot project                    -> that project's directory
	#  - scanning a loose folder with no project around it -> the folder itself
	var abs_root := ProjectSettings.globalize_path(root) if root.begins_with("res://") else root
	abs_root = abs_root.simplify_path()
	var current_base := ProjectSettings.globalize_path("res://").simplify_path()
	var cur := abs_root
	if FileAccess.file_exists(cur):
		cur = cur.get_base_dir()
	while cur != "" and cur != cur.get_base_dir():
		if FileAccess.file_exists(cur.path_join("project.godot")):
			if cur != current_base:
				return cur
			return ""
		cur = cur.get_base_dir()
	# No project.godot anywhere above the folder: treat the folder itself as
	# the res:// root so res:// references inside its .tres files resolve.
	return abs_root

func _abs_path(path: String) -> String:
	return _abs_with_base(path, _res_base)

func _abs_with_base(path: String, base: String) -> String:
	# Resolve a path against a given res:// base instead of the global one.
	if path.begins_with("res://"):
		if base != "":
			return base.path_join(path.substr(6))
		return ProjectSettings.globalize_path(path)
	return path

func _res_path_for(abs_path: String, base: String) -> String:
	# The res:// spelling of an absolute path, valid for the given base.
	if base == "":
		var localized := ProjectSettings.localize_path(abs_path)
		return localized if localized.begins_with("res://") else abs_path
	var abs_base := base.simplify_path()
	var simplified := abs_path.simplify_path()
	if simplified == abs_base:
		return "res://"
	var prefix := abs_base + "/"
	if simplified.begins_with(prefix):
		return "res://" + simplified.substr(prefix.length())
	# Outside the base folder: only usable if it lives in the running project.
	var localized2 := ProjectSettings.localize_path(abs_path)
	return localized2 if localized2.begins_with("res://") else abs_path

func _load_image(path: String) -> Image:
	if path == "" or path.begins_with("<embedded"):
		return null
	# A file written during this session may not be imported yet, or its
	# imported .ctex may still hold the previous version. Read those straight
	# from disk so the pixels match what was actually written.
	if _is_fresh_image(path):
		var fresh := _load_raw_image(path)
		if fresh != null:
			return fresh
	# Try loading as texture resource first (handles imported assets).
	# Skip ResourceLoader for external projects: res:// maps to the scanned project.
	if _res_base == "" and path.begins_with("res://"):
		var tex := load(path)
		if tex is Texture2D:
			var img := (tex as Texture2D).get_image()
			if img != null:
				if img.is_compressed():
					if img.decompress() != OK:
						return null
				if img.get_format() != Image.FORMAT_RGBA8:
					img.convert(Image.FORMAT_RGBA8)
				return img
	return _load_raw_image(path)

func _load_raw_image(path: String) -> Image:
	var image := Image.new()
	if image.load(_abs_path(path)) != OK:
		return null
	if image.is_compressed():
		if image.decompress() != OK:
			return null
	if image.get_format() != Image.FORMAT_RGBA8:
		image.convert(Image.FORMAT_RGBA8)
	return image

func _is_fresh_image(path: String) -> bool:
	if _written_images.has(path):
		return true
	return _written_images.has(_abs_path(path))

func _mark_written_image(path: String) -> void:
	_written_images[path] = true
	_written_images[_abs_path(path)] = true

func _region_fits(image: Image, region: Rect2i) -> bool:
	var image_size := image.get_size()
	return region.position.x >= 0 and region.position.y >= 0 \
		and region.end.x <= image_size.x and region.end.y <= image_size.y

func _uid_for_path(path: String) -> String:
	var id := ResourceLoader.get_resource_uid(path)
	if id != ResourceUID.INVALID_ID:
		return ResourceUID.id_to_text(id)
	# Standalone builds (and projects other than the running one) have no uid
	# cache for the scanned project, so fall back to the uid already stored in
	# the file header. Keeping it means Godot does not re-link the resource.
	return _uid_from_tres_text(path)

func _uid_from_tres_text(path: String) -> String:
	var text := _get_tres_text(path)
	if text == "":
		return ""
	var m := RegEx.create_from_string('uid="(uid://[^"]+)"').search(text)
	if m == null:
		return ""
	return m.get_string(1)

func _uid_or_empty(path: String) -> String:
	# After writing a new image, UID may not exist until import. Return "" if unknown.
	var uid := _uid_for_path(path)
	if uid != "":
		return uid
	# Fallback: read from forged .import sidecar.
	var text := _read_text(_abs_path(path) + ".import")
	if text == "":
		return ""
	var m := RegEx.create_from_string('(?m)^uid="([^"]+)"').search(text)
	return m.get_string(1) if m != null else ""

func _make_atlas_tres(tres_uid: String, tex_uid: String, tex_path: String, region: Rect2i) -> String:
	var header := '[gd_resource type="AtlasTexture" format=3'
	if tres_uid != "":
		header += ' uid="%s"' % tres_uid
	header += "]\n\n"
	var ext := ""
	if tex_uid != "":
		ext = '[ext_resource type="Texture2D" uid="%s" path="%s" id="1_atlas"]' % [tex_uid, tex_path]
	else:
		ext = '[ext_resource type="Texture2D" path="%s" id="1_atlas"]' % tex_path
	return "%s%s\n\n[resource]\natlas = ExtResource(\"1_atlas\")\nregion = Rect2(%d, %d, %d, %d)\n" % [
		header,
		ext,
		region.position.x,
		region.position.y,
		region.size.x,
		region.size.y,
	]

func _get_tres_text(path: String) -> String:
	if _written_tres.has(path):
		if VERBOSE:
			print("AtlasPacker: override hit for %s" % path)
		return String(_written_tres[path])
	# Try normalized key match (guards against double-slash / path form differences).
	var simple := path.simplify_path() if path.begins_with("res://") else path
	for key in _written_tres.keys():
		var k := String(key)
		if k == path or k.simplify_path() == simple:
			if VERBOSE:
				print("AtlasPacker: override hit(normalized) for %s" % path)
			return String(_written_tres[key])
	var txt := _read_text(_abs_path(path))
	if VERBOSE:
		print("AtlasPacker: disk read for %s (len=%d)" % [path, txt.length()])
	return txt

func _read_text(abs_path: String) -> String:
	# Read as raw bytes so a stray invalid UTF-8 byte does not make Godot log
	# a unicode parse error (and does not mangle the text we may write back).
	var f := FileAccess.open(abs_path, FileAccess.READ)
	if f == null:
		return ""
	var length := f.get_length()
	var bytes := f.get_buffer(maxi(length, 0))
	f.close()
	if bytes.is_empty():
		return ""
	# Decode without triggering FileAccess.get_as_text()'s UTF-8 parse error.
	return bytes.get_string_from_utf8()

func _remember_tres(path: String, text: String) -> void:
	_written_tres[path] = text
	_written_tres[path.simplify_path()] = text
	_written_tres[_abs_path(path)] = text

func _write_text_file(path: String, text: String) -> bool:
	var abs_path := _abs_path(path)
	var existing := _read_text(abs_path)
	if existing == text:
		# Already up to date: that still counts as done.
		_remember_tres(path, text)
		return true
	var file := FileAccess.open(abs_path, FileAccess.WRITE)
	if file == null:
		push_error("AtlasPacker: could not write %s (%s)" % [path, error_string(FileAccess.get_open_error())])
		return false
	file.store_string(text)
	file.flush()
	file.close()
	_remember_tres(path, text)
	print("AtlasPacker: wrote %s" % path)
	return true

func _forge_import(abs_new_image: String, res_new_image: String, parent_image_path: String) -> void:
	# Forge a .import sidecar so Godot can recognize a newly created image
	# without a manual reimport/restart. Copies settings from the parent image.
	# The sidecar lives next to the absolute path, while the path it points at
	# is the res:// one - that is what Godot expects inside an .import file.
	var import_path := abs_new_image + ".import"
	if FileAccess.file_exists(import_path):
		return
	# Don't forge a file from itself (can happen when an unpacked slice maps
	# back to the same image path as its source).
	if _abs_path(parent_image_path) == abs_new_image.simplify_path():
		return
	var text := _read_text(_abs_path(parent_image_path) + ".import")
	if text == "":
		return
	var old_source := ""
	var src_m := RegEx.create_from_string('(?m)^source_file="([^"]+)"').search(text)
	if src_m:
		old_source = src_m.get_string(1)
	if old_source == "":
		return
	var new_uid := ResourceUID.id_to_text(ResourceUID.create_id())
	var old_hash := old_source.md5_text()
	var new_hash := res_new_image.md5_text()
	var old_dest_name := old_source.get_file() + "-" + old_hash + ".ctex"
	var new_dest_name := res_new_image.get_file() + "-" + new_hash + ".ctex"

	text = RegEx.create_from_string('(?m)^uid="[^"]+"').sub(text, 'uid="%s"' % new_uid, true)
	text = text.replace('source_file="%s"' % old_source, 'source_file="%s"' % res_new_image)
	text = text.replace(old_dest_name, new_dest_name)
	# Fallback: replace any remaining old hash occurrences.
	if old_hash != new_hash:
		text = text.replace(old_hash, new_hash)

	var f := FileAccess.open(import_path, FileAccess.WRITE)
	if f == null:
		push_warning("AtlasPacker: could not forge import for %s" % res_new_image)
		return
	f.store_string(text)
	f.flush()
	f.close()
	print("AtlasPacker: forged import %s" % import_path)

#region 🧲 Snap Together

# "I made two atlases, now put them together" in one click.
#
# Every sheet that was scanned is merged into a single sheet. The .tres files
# follow their slice to the new sheet, and the sheets that are left empty are
# removed, so the folder does not keep a pile of dead sheets.

func _snap_together() -> void:
	if _entries.is_empty():
		_status.text = "Snap Together: nothing scanned to merge."
		return
	if _groups.is_empty():
		_status.text = "Snap Together: no sheets found."
		return

	# The merged sheet gets a name of its own, so it is obvious what it is:
	# Atlas.webp, next to the sheets it replaces.
	var first_group: Dictionary = _groups[0]
	var dest_abs := String(first_group.get("abs_path", "")).simplify_path()
	if dest_abs == "":
		_status.text = "Snap Together: the first sheet has no file on disk."
		return
	var base_abs := _free_sheet_path(dest_abs.get_base_dir(), "Atlas")

	var items := _build_pixel_items(_entries)
	if items.is_empty():
		_status.text = "Snap Together: could not read the source images."
		return

	var plan := _layout_rows(_shelf_rows(items, _sheet_width), _sheet_height, 0, false)
	var result := _write_sheet_set(plan, base_abs)
	if not result["ok"]:
		_status.text = "Snap Together: %s" % result["error"]
		return
	var sheet_paths: Array = result["sheets"]
	var sheet_of: Dictionary = result["sheet_of"]
	var rects: Dictionary = result["rects"]

	for sheet_abs in sheet_paths:
		var atlas_res_path := _res_path_for(String(sheet_abs), _res_base)
		if ProjectSettings.localize_path(String(sheet_abs)).begins_with("res://"):
			_forge_import(String(sheet_abs), atlas_res_path, String(items[0]["source_path"]))

	# Point every .tres at the sheet its slice landed in.
	var wrote := 0
	for i in items.size():
		var item: Dictionary = items[i]
		var sheet_abs := String(sheet_paths[int(sheet_of[i])])
		var region: Rect2i = rects[i]
		for entry in item["entries"]:
			if _write_slice_tres(entry, sheet_abs, region):
				wrote += 1

	# The sheets that were merged away are dead weight now: nothing points at
	# them any more. They go, so the folder stays clean.
	var removed := _remove_unused_sheets(sheet_paths)
	var kept := _sheets_still_used()

	var names: Array[String] = []
	var sizes: Array = result["sizes"]
	for i in sheet_paths.size():
		var sz: Vector2i = sizes[i]
		names.append("%s (%dx%d)" % [String(sheet_paths[i]).get_file(), sz.x, sz.y])

	var msg := "Snap Together: merged %d sheet(s) and %d slice(s) into %s. Rewrote %d .tres file(s)." % [_groups.size(), _entries.size(), ", ".join(names), wrote]
	if not removed.is_empty():
		msg += " Removed %d sheet(s) that nothing points at any more: %s." % [removed.size(), ", ".join(removed)]
	if not kept.is_empty():
		msg += " Kept %d sheet(s) that are still in use: %s." % [kept.size(), ", ".join(kept)]
	call_deferred("_refresh_after_write", msg, _entries_focus_dir(_entries))
	print(msg)

func _entries_focus_dir(entries: Array) -> String:
	# The folder that holds the slice resources. The next scan looks there, so
	# the resources are found again and the sheet they point at can be used
	# as a pack target again.
	if entries.is_empty():
		return ""
	return _abs_path(String(entries[0]["tres_path"])).get_base_dir()

func _sheets_still_used() -> Array[String]:
	# The sheets that are still pointed at after a merge. They are left alone:
	# they hold slices that this tool did not scan.
	var used: Array[String] = []
	for group in _groups:
		var sheet_abs := String(group.get("abs_path", "")).simplify_path()
		if sheet_abs == "":
			continue
		if _sheet_used_by_others(sheet_abs):
			used.append(sheet_abs.get_file())
	return used

func _clean_unused_sheets() -> void:
	# The same clean up as after a merge, but on demand: every sheet that
	# nothing points at any more is removed.
	if _groups.is_empty():
		_status.text = "Clean Up: nothing scanned."
		return
	var removed := _remove_unused_sheets([])
	if removed.is_empty():
		_status.text = "Clean Up: every sheet is still in use."
		return
	var msg := "Clean Up: removed %d unused sheet(s): %s." % [removed.size(), ", ".join(removed)]
	call_deferred("_refresh_after_write", msg, "")
	print(msg)

func _sheet_used_by_others(sheet_abs: String, exclude: Array = []) -> bool:
	# True when a .tres that is not rewritten still points at this sheet.
	for path in _candidate_tres_paths(sheet_abs):
		if exclude.has(path):
			continue
		var text := _get_tres_text(path)
		if text == "":
			continue
		if _text_points_at(text, sheet_abs):
			return true
	return false

func _text_points_at(text: String, sheet_abs: String) -> bool:
	# Does this .tres point at that sheet?
	var res_path := _res_path_for(sheet_abs, _res_base)
	if res_path != "" and text.contains(res_path):
		return true
	if text.contains(sheet_abs):
		return true
	# A bare file name only counts when it is used as a resource path.
	return text.contains('path="%s"' % sheet_abs.get_file())

func _candidate_tres_paths(sheet_abs: String) -> Array[String]:
	# Every .tres that could point at this sheet: the ones found by the last
	# scan and the ones that sit next to the sheet itself.
	var out: Array[String] = []
	var seen: Dictionary = {}
	for path in _scanned_tres_paths:
		if not seen.has(path):
			seen[path] = true
			out.append(path)
	var dir_path := sheet_abs.get_base_dir()
	if dir_path != "":
		for path in _list_tres_cached(dir_path):
			if not seen.has(path):
				seen[path] = true
				out.append(path)
	return out

func _list_tres_cached(dir_path: String) -> Array[String]:
	# The .tres files of a folder, looked up once and remembered.
	var key := dir_path.simplify_path()
	if _tres_cache.has(key):
		var cached: Array = _tres_cache[key]
		return cached
	var found := _list_tres_files(dir_path)
	_tres_cache[key] = found
	return found

func _remove_unused_sheets(keep_sheets: Array) -> Array[String]:
	# Removes the sheets that nothing points at any more. A sheet that is still
	# used, or that lives outside the folder that was scanned, is kept.
	var removed: Array[String] = []
	var root := _root_input.text.strip_edges()
	for group in _groups:
		var sheet_abs := String(group.get("abs_path", "")).simplify_path()
		if sheet_abs == "" or keep_sheets.has(sheet_abs):
			continue
		if root != "" and not _is_under_root(sheet_abs, root):
			continue
		if _sheet_used_by_others(sheet_abs):
			continue
		var err := DirAccess.remove_absolute(sheet_abs)
		if err != OK:
			continue
		removed.append(sheet_abs.get_file())
		# The import sidecar goes with it, or Godot complains about a file that
		# is not there any more.
		var import_path := sheet_abs + ".import"
		if FileAccess.file_exists(import_path):
			DirAccess.remove_absolute(import_path)
		_generated_sheets.erase(sheet_abs)
		_forget_in_registry(sheet_abs.get_base_dir(), sheet_abs.get_file())
	return removed

#endregion

#region 🧾 Generated-sheet registry

# A sheet this tool produced must never be packed into the next sheet: the
# sprites of the old sheet would be copied over and over, one extra copy per
# run. The list of sheets lives in the app's own data folder, so the rule also
# holds for sheets that were packed in an earlier session, and a project
# folder stays free of sidecar files.

func _is_generated_sheet(abs_path: String) -> bool:
	if _generated_sheets.has(abs_path):
		return true
	return _registry_lists(abs_path)

func _merge_into_registry(dir_path: String, file_names: Array) -> void:
	# The list of sheets this tool produced. It lives in the app's own data
	# folder, so a project folder stays clean: no sidecar file in it.
	var registry := _read_json(USER_PACK_REGISTRY)
	if registry.is_empty():
		registry = {"version": 2, "folders": {}}
	var folders: Dictionary = registry.get("folders", {})
	var key := dir_path.simplify_path()
	var sheets: Array = folders.get(key, [])
	var changed := false
	for file_name in file_names:
		var name := String(file_name)
		if not sheets.has(name):
			sheets.append(name)
			changed = true
	if not changed and folders.has(key):
		return
	sheets.sort()
	folders[key] = sheets
	registry["folders"] = folders
	registry["version"] = 2
	_write_json(USER_PACK_REGISTRY, registry)

func _forget_in_registry(dir_path: String, file_name: String) -> void:
	# A sheet that was removed does not have to be remembered any more.
	var registry := _read_json(USER_PACK_REGISTRY)
	if registry.is_empty():
		return
	var folders: Dictionary = registry.get("folders", {})
	var key := dir_path.simplify_path()
	if not folders.has(key):
		return
	var sheets: Array = folders[key]
	if not sheets.has(file_name):
		return
	sheets.erase(file_name)
	folders[key] = sheets
	registry["folders"] = folders
	_write_json(USER_PACK_REGISTRY, registry)

func _migrate_legacy_registries(root: String) -> int:
	# The old registry was a ".atlas_packer.json" in the folder it described.
	# It existed only for this tool and every user had to delete it by hand.
	# Its contents move into the app data and the file is removed.
	var removed := 0
	var abs_root := _abs_path(root).simplify_path()
	if abs_root == "" or not DirAccess.dir_exists_absolute(abs_root):
		return 0
	var found: Array[String] = []
	_find_legacy_registries(abs_root, found)
	for path in found:
		var data := _read_json(path)
		var sheets: Array = data.get("sheets", [])
		if not sheets.is_empty():
			_merge_into_registry(path.get_base_dir(), sheets)
		if DirAccess.remove_absolute(path) == OK:
			removed += 1
		else:
			push_warning("AtlasPacker: could not remove %s" % path)
	return removed

func _find_legacy_registries(path: String, out: Array[String]) -> void:
	# The sidecar is a hidden file and hidden files are not listed, so it is
	# looked up by name in every folder that is walked.
	var sidecar := path.path_join(LEGACY_PACK_REGISTRY_NAME)
	if FileAccess.file_exists(sidecar):
		out.append(sidecar)
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var entry_name := dir.get_next()
	while entry_name != "":
		if dir.current_is_dir() and not entry_name.begins_with("."):
			_find_legacy_registries(path.path_join(entry_name), out)
		entry_name = dir.get_next()
	dir.list_dir_end()

func _register_generated_sheet(abs_path: String, source_dir: String) -> void:
	_generated_sheets[abs_path] = true
	_add_to_registry(abs_path.get_base_dir(), abs_path.get_file())
	if source_dir != "" and source_dir.simplify_path() != abs_path.get_base_dir().simplify_path():
		# The sheet may live elsewhere, but a copy of it in the source folder
		# must not be packed again either.
		_add_to_registry(source_dir, abs_path.get_file())

func _add_to_registry(dir_path: String, file_name: String) -> void:
	_merge_into_registry(dir_path, [file_name])

func _registry_lists(abs_path: String) -> bool:
	var registry := _read_json(USER_PACK_REGISTRY)
	if registry.is_empty():
		return false
	var folders: Dictionary = registry.get("folders", {})
	var key := abs_path.get_base_dir().simplify_path()
	if not folders.has(key):
		return false
	var sheets: Array = folders[key]
	return sheets.has(abs_path.get_file())
func _read_json(path: String) -> Dictionary:
	var text := _read_text(path)
	if text == "":
		return {}
	var parsed = JSON.parse_string(text)
	return parsed if parsed is Dictionary else {}

func _write_json(path: String, data: Dictionary) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_warning("AtlasPacker: could not write %s (%s)" % [path, error_string(FileAccess.get_open_error())])
		return
	f.store_string(JSON.stringify(data, "\t"))
	f.flush()
	f.close()
	print("AtlasPacker: wrote %s" % path)

#endregion

#region 🔧 Editor integration

func _request_editor_rescan() -> void:
	# Ask the editor to re-import the images we just wrote. This does NOT
	# rescan the atlases -- _refresh_after_write() does that. Only available
	# in the editor, and looked up dynamically so the tool still runs as a
	# plain scene (or in an exported build) without parse errors.
	if not Engine.is_editor_hint():
		return
	var editor := Engine.get_singleton("EditorInterface")
	if editor == null:
		return
	var fs = editor.call("get_resource_filesystem")
	if fs != null and fs.has_method("scan"):
		fs.call("scan")

func _refresh_after_write(message: String, focus_dir: String = "") -> void:
	# The single end-of-write path: let the editor re-import the new images,
	# rebuild the atlas list, then report what happened.
	_request_editor_rescan()
	var parts: Array[String] = [message]
	if focus_dir != "":
		# Point the scan at what was just written, so the new sheet shows up
		# on the canvas instead of an empty view.
		parts.append("Showing %s (just written)." % _focus_dir(focus_dir))
	_scan()
	parts.append(_status.text)
	_status.text = "\n".join(parts)

func _focus_dir(dir_path: String) -> String:
	# Point the scan at a folder: res:// when it sits inside the running
	# project, the absolute path otherwise.
	var abs_dir := _abs_path(dir_path).simplify_path()
	var localized := ProjectSettings.localize_path(abs_dir)
	_root_input.text = localized if localized.begins_with("res://") else abs_dir
	return _root_input.text

#endregion

#region 🖱️ Drag, drop and shortcuts

func _can_drop_data(_at_position: Vector2, data: Variant) -> bool:
	# Files that are dropped on the window: images are packed, folders and
	# .tres files are scanned.
	if not data is Dictionary:
		return false
	var files: PackedStringArray = (data as Dictionary).get("files", PackedStringArray())
	for file in files:
		var path := String(file)
		if DirAccess.dir_exists_absolute(path):
			return true
		var ext := path.get_extension().to_lower()
		if ext in ["png", "webp", "jpg", "jpeg", "bmp", "tres"]:
			return true
	return false


func _forward_drag_data(_at_position: Vector2) -> Variant:
	# Files dragged in from the desktop bring their own data, so there is
	# nothing to drag here.
	return {}
func _drop_data(_at_position: Vector2, data: Variant) -> void:
	if not data is Dictionary:
		return
	var files: PackedStringArray = (data as Dictionary).get("files", PackedStringArray())
	var images: Array[String] = []
	for file in files:
		var path := String(file)
		if DirAccess.dir_exists_absolute(path):
			# A folder: scan it.
			_root_input.text = path
			_scan()
			return
		var ext := path.get_extension().to_lower()
		if ext == "tres":
			# A .tres: scan the folder it lives in.
			_root_input.text = path.get_base_dir()
			_scan()
			return
		if ext in ["png", "webp", "jpg", "jpeg", "bmp"]:
			images.append(path)
	if images.is_empty():
		return
	_ask_pack_images_output(images)

func _ask_pack_images_output(files: Array[String]) -> void:
	# Remember the files and ask where the sheet should be saved.
	_pack_folder_files = files
	var default_dir := _abs_path(files[0]).get_base_dir()
	var default_path := default_dir.path_join(PACK_FILE_NAME)
	if DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE):
		DisplayServer.file_dialog_show("Save Packed Atlas", default_dir, PACK_FILE_NAME, false, DisplayServer.FILE_DIALOG_MODE_SAVE_FILE, PackedStringArray(["*.webp ; WebP Image"]), _on_native_pack_file_selected)
		return
	_pack_dialog.current_path = default_path
	_pack_dialog.popup_centered()

func _unhandled_key_input(event: InputEvent) -> void:
	# Shortcuts for the things that are done most often.
	if not (event is InputEventKey):
		return
	var key := event as InputEventKey
	if not key.pressed or key.echo:
		return
	if key.ctrl_pressed or key.meta_pressed:
		match key.keycode:
			KEY_A:
				_select_all()
				accept_event()
			KEY_D:
				_clear_selection()
				accept_event()
			KEY_S:
				_snap_together()
				accept_event()
			KEY_P:
				_on_pack_pressed()
				accept_event()
	elif key.keycode == KEY_ESCAPE:
		_clear_selection()
		accept_event()

#endregion
