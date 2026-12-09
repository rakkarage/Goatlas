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
# Sidecar that remembers which files in a folder this tool produced, so a
# sheet is never packed into the next sheet.
const PACK_REGISTRY_NAME := ".atlas_packer.json"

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

# written this session: the editor cache is stale for these
var _written_tres: Dictionary = {} # tres_path -> written text
var _written_images: Dictionary = {} # image path -> true (import may lag/stale)
# Sheets this tool produced. A sheet that we generated must never be packed
# into a new sheet, or the sprites end up nested row after row.
var _generated_sheets: Dictionary = {} # absolute path -> true
# The sheet the tool wrote last. It stays on screen even when no .tres points
# at it yet: a fresh sheet has no slice resources until they are written.
var _focus_sheet := ""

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
	_status.text = "Scanned %d AtlasTexture(s) across %d source image(s). Root: %s%s | written overrides: %d" % [_entries.size(), _groups.size(), root, base_note, _written_tres.size()]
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
		# Disambiguate if a different slice would overwrite the same filename.
		if FileAccess.file_exists(_abs_path(out_path)):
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
	_pack_folder_files = files
	var default_dir := _abs_path(files[0]).get_base_dir()
	var default_path := default_dir.path_join(PACK_FILE_NAME)
	if DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE):
		DisplayServer.file_dialog_show("Save Packed Atlas", default_dir, PACK_FILE_NAME, false, DisplayServer.FILE_DIALOG_MODE_SAVE_FILE, PackedStringArray(["*.webp ; WebP Image"]), _on_native_pack_file_selected)
		return
	_pack_dialog.current_path = default_path
	_pack_dialog.popup_centered()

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

	# --- 3. load the pixels ----------------------------------------------
	var packed_items: Array[Dictionary] = []
	for img_path in filtered:
		var image := _load_raw_image(img_path)
		if image == null:
			_status.text = "Pack Images: could not read image %s" % img_path
			return
		packed_items.append({
			"name": img_path.get_file().get_basename(),
			"source_path": img_path,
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

	# --- 4. build and save the sheet --------------------------------------
	var placement := _shelf_pack(packed_items, _sheet_width)
	var sheet_size: Vector2i = placement["size"]
	var rects: Array = placement["rects"]
	var canvas := Image.create_empty(sheet_size.x, sheet_size.y, false, Image.FORMAT_RGBA8)
	canvas.fill(Color(0, 0, 0, 0))
	for i in packed_items.size():
		var img: Image = packed_items[i]["image"]
		canvas.blit_rect(img, Rect2i(Vector2i.ZERO, img.get_size()), (rects[i] as Rect2i).position)

	var out_dir := abs_out.get_base_dir()
	if not DirAccess.dir_exists_absolute(out_dir):
		DirAccess.make_dir_recursive_absolute(out_dir)
	var save_err := canvas.save_webp(abs_out, false, 1.0)
	if save_err != OK:
		_status.text = "Pack Images: could not save %s (%s)" % [out_path, error_string(save_err)]
		return
	_mark_written_image(out_path)
	_register_generated_sheet(abs_out, "")
	_focus_sheet = abs_out

	var atlas_res_path := _res_path_for(abs_out, dest_base)
	# Only forge an import file when the sheet really lives in the running
	# project: a res:// path is meaningless in a project we are not part of.
	if ProjectSettings.localize_path(abs_out).begins_with("res://"):
		_forge_import(abs_out, atlas_res_path, String(packed_items[0]["source_path"]))
	var tex_uid := _uid_or_empty(atlas_res_path)
	if tex_uid == "":
		tex_uid = _uid_or_empty(abs_out)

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
			wrote = _write_sprite_frames(packed_items, rects, abs_out, atlas_res_path, tex_uid, dest_dir, dest_base)
		_:
			# One AtlasTexture .tres per image, next to the atlas.
			for i in packed_items.size():
				var item: Dictionary = packed_items[i]
				var dst: Rect2i = rects[i]
				var source_abs := String(item["source_path"]).simplify_path()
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
				var tres_text := _make_atlas_tres(tres_uid, tex_uid, atlas_res_path, dst)
				if _write_text_file(tres_path, tres_text):
					wrote += 1

	var msg := ""
	match _output_mode:
		OutputMode.ATLAS_ONLY:
			msg = "Pack Images: packed %d image(s) -> %s (%dx%d). No slice resources." % [packed_items.size(), out_path, sheet_size.x, sheet_size.y]
		OutputMode.SPRITE_FRAMES:
			msg = "Pack Images: packed %d image(s) -> %s (%dx%d), wrote %d frame(s) into one SpriteFrames file." % [packed_items.size(), out_path, sheet_size.x, sheet_size.y, wrote]
		_:
			msg = "Pack Images: packed %d image(s) -> %s (%dx%d), wrote %d .tres file(s) in %s." % [packed_items.size(), out_path, sheet_size.x, sheet_size.y, wrote, dest_dir]
	if skipped_sheets > 0:
		msg += " Skipped %d sheet(s) this tool had packed before (packing them again would copy the sprites into the new sheet)." % skipped_sheets
	if skipped > 0:
		msg += " Left %d existing .tres file(s) alone (%s)." % [skipped, ", ".join(skipped_atlases.slice(0, 3))]
	msg += "\nThe folder the images came from was not touched. The original images were kept: delete them yourself if you want the sheet to be the only copy."
	call_deferred("_refresh_after_write", msg, out_dir)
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

func _write_sprite_frames(items: Array[Dictionary], rects: Array, sheet_abs: String, sheet_res_path: String, sheet_uid: String, dest_dir: String, dest_base: String) -> int:
	# One SpriteFrames file that holds every slice as a frame. The sheet is
	# referenced once; Godot stores a frame that is a region of a texture as
	# an AtlasTexture, so the regions live inline in this one file.
	var frames: Array[Dictionary] = []
	for i in items.size():
		frames.append({"name": String(items[i]["name"]), "rect": rects[i]})
	var tres_path := dest_dir.path_join("%s.tres" % sheet_abs.get_file().get_basename())
	var tres_res_path := _res_path_for(tres_path, dest_base)
	var tres_uid := _uid_for_path(tres_res_path)
	if tres_uid == "":
		tres_uid = _uid_from_tres_text(tres_path)
	var text := _make_sprite_frames_tres(tres_uid, sheet_res_path, sheet_uid, frames)
	if _write_text_file(tres_path, text):
		return 1
	return 0

func _make_sprite_frames_tres(tres_uid: String, sheet_res_path: String, sheet_uid: String, frames: Array[Dictionary]) -> String:
	var parts: Array[String] = []
	parts.append('[gd_resource type="SpriteFrames" load_steps=%d format=3' % (frames.size() + 2))
	if tres_uid != "":
		parts.append(' uid="%s"' % tres_uid)
	parts.append("]\n\n")
	parts.append('[ext_resource type="Texture2D"')
	if sheet_uid != "":
		parts.append(' uid="%s"' % sheet_uid)
	parts.append(' path="%s" id="1_sheet"]\n\n' % sheet_res_path)
	var frame_refs: Array[String] = []
	for i in frames.size():
		var frame: Dictionary = frames[i]
		var sub_id := "AtlasTexture_%d" % i
		var r: Rect2i = frame["rect"]
		parts.append('[sub_resource type="AtlasTexture" id="%s"]\n' % sub_id)
		parts.append('resource_name = "%s"\n' % String(frame["name"]))
		parts.append('atlas = ExtResource("1_sheet")\n')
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
	var items := _selected_entries()
	if items.is_empty():
		_status.text = "Pack: nothing selected."
		return
	out_path = out_path.strip_edges()
	if out_path == "":
		out_path = DEFAULT_PACK_OUTPUT

	# Load pixels for each selected entry.
	var packed_items: Array[Dictionary] = []
	for item in items:
		var source_image := _load_image(String(item["source_image_path"]))
		if source_image == null:
			_status.text = "Pack: missing source image %s" % item["source_image_path"]
			return
		var region: Rect2i = item["region"]
		if not _region_fits(source_image, region):
			_status.text = "Pack: region %s outside %s for %s" % [region, item["source_image_path"], item["tres_path"]]
			return
		packed_items.append({
			"item": item,
			"image": source_image.get_region(region),
			"size": region.size,
		})

	# Packing into an existing group sheet (attach-back anchor)?
	var abs_out := _abs_path(out_path).simplify_path()
	var target_group := _group_for_path(abs_out)
	var canvas: Image = null
	var base_y := 0
	var max_w := _sheet_width
	if not target_group.is_empty():
		var existing := _load_image(String(target_group.get("image_path", out_path)))
		if existing != null:
			canvas = existing.duplicate()
			# Keep a gutter between the old content and the new block, so the
			# two cannot bleed into each other.
			base_y = canvas.get_height() + _gutter
			max_w = maxi(canvas.get_width(), _sheet_width)
		else:
			var sz: Vector2i = target_group.get("size", Vector2i(_sheet_width, _sheet_width))
			canvas = Image.create_empty(maxi(sz.x, _sheet_width), maxi(sz.y, 1), false, Image.FORMAT_RGBA8)
			canvas.fill(Color(0, 0, 0, 0))
			max_w = maxi(sz.x, _sheet_width)

	var placement := _shelf_pack(packed_items, max_w)
	var rects: Array = placement["rects"]
	var sheet_size: Vector2i = placement["size"]
	if canvas == null:
		canvas = Image.create_empty(sheet_size.x, sheet_size.y, false, Image.FORMAT_RGBA8)
		canvas.fill(Color(0, 0, 0, 0))
	else:
		var needed_h := base_y + sheet_size.y
		if needed_h > canvas.get_height():
			var grown := Image.create_empty(canvas.get_width(), needed_h, false, Image.FORMAT_RGBA8)
			grown.fill(Color(0, 0, 0, 0))
			grown.blit_rect(canvas, Rect2i(Vector2i.ZERO, canvas.get_size()), Vector2i.ZERO)
			canvas = grown

	for i in packed_items.size():
		var dst: Rect2i = rects[i]
		dst.position.y += base_y
		var img: Image = packed_items[i]["image"]
		canvas.blit_rect(img, Rect2i(Vector2i.ZERO, img.get_size()), dst.position)

	var out_dir := abs_out.get_base_dir()
	if not DirAccess.dir_exists_absolute(out_dir):
		DirAccess.make_dir_recursive_absolute(out_dir)
	var save_err := canvas.save_webp(abs_out, false, 1.0)
	if save_err != OK:
		_status.text = "Pack: could not save %s (%s)" % [out_path, error_string(save_err)]
		return
	_mark_written_image(out_path)
	_register_generated_sheet(abs_out, out_dir)
	_focus_sheet = abs_out
	var atlas_res_path := _res_path_for(abs_out, _res_base)
	if ProjectSettings.localize_path(abs_out).begins_with("res://"):
		_forge_import(abs_out, atlas_res_path, String(packed_items[0]["item"]["source_image_path"]))
	var tex_uid := _uid_or_empty(atlas_res_path)
	if tex_uid == "":
		tex_uid = _uid_or_empty(abs_out)

	var wrote := 0
	for i in packed_items.size():
		var item: Dictionary = packed_items[i]["item"]
		var dst: Rect2i = rects[i]
		dst.position.y += base_y
		var tres_path := String(item["tres_path"])
		var tres_uid := _uid_for_path(tres_path)
		if tres_uid == "":
			tres_uid = _uid_from_tres_text(tres_path)
		var tres_text := _make_atlas_tres(tres_uid, tex_uid, atlas_res_path, dst)
		if _write_text_file(tres_path, tres_text):
			wrote += 1

	var msg := "Pack: wrote %s (%dx%d), rewrote %d/%d .tres file(s)." % [out_path, canvas.get_width(), canvas.get_height(), wrote, packed_items.size()]
	call_deferred("_refresh_after_write", msg, out_dir)
	print(msg)

func _group_for_path(abs_path: String) -> Dictionary:
	for g in _groups:
		if String(g.get("abs_path", "")) == abs_path:
			return g
	return {}

func _shelf_pack(items: Array[Dictionary], max_width: int) -> Dictionary:
	# Shelf packing: fill a row, wrap to the next one when it does not fit.
	# The gap keeps a transparent space between neighbours so that linear
	# filtering cannot bleed one sprite into the next.
	var x := 0
	var y := 0
	var shelf_h := 0
	var used_w := 0
	var rects: Array = []
	for entry in items:
		var item_size: Vector2i = entry["size"]
		var w: int = maxi(item_size.x, 1)
		var h: int = maxi(item_size.y, 1)
		if x > 0 and x + w > max_width:
			y += shelf_h + _gutter
			x = 0
			shelf_h = 0
		elif x > 0:
			x += _gutter
		rects.append(Rect2i(x, y, w, h))
		x += w
		shelf_h = maxi(shelf_h, h)
		used_w = maxi(used_w, x)
	var total_h := y + shelf_h
	# Round to a small margin; keep deterministic.
	return {"size": Vector2i(maxi(used_w, 1), maxi(total_h, 1)), "rects": rects}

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
	var f := FileAccess.open(abs_path, FileAccess.READ)
	if f == null:
		return ""
	var text := f.get_as_text()
	f.close()
	return text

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

#region 🧾 Generated-sheet registry

# A sheet this tool produced must never be packed into the next sheet: the
# sprites of the old sheet would be copied over and over, one extra copy per
# run. The registry is a small sidecar in the folder, so the rule also holds
# for sheets that were packed in an earlier session.

func _is_generated_sheet(abs_path: String) -> bool:
	if _generated_sheets.has(abs_path):
		return true
	return _registry_lists(abs_path)

func _register_generated_sheet(abs_path: String, source_dir: String) -> void:
	_generated_sheets[abs_path] = true
	_add_to_registry(abs_path.get_base_dir(), abs_path.get_file())
	if source_dir != "" and source_dir.simplify_path() != abs_path.get_base_dir().simplify_path():
		# The sheet may live elsewhere, but a copy of it in the source folder
		# must not be packed again either.
		_add_to_registry(source_dir, abs_path.get_file())

func _add_to_registry(dir_path: String, file_name: String) -> void:
	var registry_path := dir_path.path_join(PACK_REGISTRY_NAME)
	var registry := _read_json(registry_path)
	if registry.is_empty():
		registry = {"version": 1, "sheets": []}
	var sheets: Array = registry.get("sheets", [])
	if not sheets.has(file_name):
		sheets.append(file_name)
		sheets.sort()
	registry["sheets"] = sheets
	_write_json(registry_path, registry)

func _registry_lists(abs_path: String) -> bool:
	var registry := _read_json(abs_path.get_base_dir().path_join(PACK_REGISTRY_NAME))
	if registry.is_empty():
		return false
	var sheets: Array = registry.get("sheets", [])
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
