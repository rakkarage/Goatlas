extends Node

var FIXTURE := ""
var FIXTURE_RES := ""

var failures: Array[String] = []
var checks := 0

func _ready() -> void:
    FIXTURE = _tmp("snap")
    FIXTURE_RES = "res://tests/tmp/snap"
    _build_fixture()
    var tool = load("res://atlas_packer.tscn").instantiate()
    add_child(tool)
    await get_tree().process_frame

    print("--- scan ---")
    tool.get_node("%RootInput").text = FIXTURE_RES
    tool.call("_scan")
    _check("scan finds 2 sheets", tool.get("_groups").size() == 2, str(tool.get("_groups").size()))
    _check("scan finds 3 slices", tool.get("_entries").size() == 3, str(tool.get("_entries").size()))
    _check("legacy sidecar removed from the project", not FileAccess.file_exists(FIXTURE + "/.atlas_packer.json"))
    var registry := _read_json("user://atlas_packer_registry.json")
    var folders: Dictionary = registry.get("folders", {})
    _check("registry moved to the app data", folders.has(FIXTURE), JSON.stringify(registry))

    print("--- snap together ---")
    tool.call("_snap_together")
    await get_tree().process_frame
    await get_tree().process_frame

    _check("merged sheet written", FileAccess.file_exists(FIXTURE + "/Atlas.webp"))
    _check("old sheet a removed", not FileAccess.file_exists(FIXTURE + "/sheet_a.png"))
    _check("old sheet b removed", not FileAccess.file_exists(FIXTURE + "/sheet_b.png"))
    _check("slice resources kept", FileAccess.file_exists(FIXTURE + "/a1.tres") and FileAccess.file_exists(FIXTURE + "/b1.tres"))
    _check("exactly one sheet left", _sheets_in(FIXTURE).size() == 1, str(_sheets_in(FIXTURE)))

    var sheet := Image.load_from_file(FIXTURE + "/Atlas.webp")
    _check("merged sheet readable", sheet != null)
    if sheet != null:
        _check_slice("a1 keeps its red pixels", FIXTURE + "/a1.tres", sheet, Color(1, 0, 0, 1))
        _check_slice("a2 keeps its green pixels", FIXTURE + "/a2.tres", sheet, Color(0, 1, 0, 1))
        _check_slice("b1 keeps its blue pixels", FIXTURE + "/b1.tres", sheet, Color(0, 0, 1, 1))
        _check("all three slices fit on the sheet", _all_inside(FIXTURE, sheet), "")

    print("--- size limit: 64 x 64 ---")
    tool.call("_on_sheet_width_changed", 64.0)
    tool.call("_on_sheet_height_changed", 64.0)
    tool.call("_scan")
    tool.call("_snap_together")
    await get_tree().process_frame
    await get_tree().process_frame
    var sheets := _sheets_in(FIXTURE)
    _check("overflow went into a second sheet", sheets.size() >= 2, str(sheets))
    var all_inside := true
    for s in sheets:
        var img := Image.load_from_file(s)
        if img == null:
            all_inside = false
            continue
        if not _all_inside(FIXTURE, img):
            all_inside = false
    _check("every slice still sits inside its sheet", all_inside, "")
    _check("no sheet is taller than the limit", _heights_ok(sheets, 64), str(_heights(sheets)))

    print("")
    if failures.is_empty():
        print("ALL %d CHECKS PASSED" % checks)
    else:
        print("%d of %d CHECKS FAILED:" % [failures.size(), checks])
        for f in failures:
            print("  - ", f)
    _cleanup_fixture()
    get_tree().quit(0 if failures.is_empty() else 1)

func _check_slice(label: String, tres_path: String, sheet: Image, expected: Color) -> void:
    var info := _read_tres(tres_path)
    var region: Rect2i = info["region"]
    var px := sheet.get_pixel(region.position.x, region.position.y)
    _check(label, px.is_equal_approx(expected), "got %s want %s at %s" % [px, expected, region])

func _all_inside(dir_path: String, _unused: Image) -> bool:
    for tres_path in ["a1.tres", "a2.tres", "b1.tres"]:
        var info := _read_tres(dir_path + "/" + tres_path)
        var region: Rect2i = info["region"]
        var atlas := String(info["atlas"])
        var sheet_path := dir_path + "/" + atlas.get_file() if atlas.begins_with("res://") else atlas
        var sheet := Image.load_from_file(sheet_path)
        if sheet == null:
            return false
        if region.end.x > sheet.get_width() or region.end.y > sheet.get_height():
            return false
    return true

func _heights(sheets: Array) -> Array:
    var out: Array = []
    for s in sheets:
        var img := Image.load_from_file(s)
        out.append(0 if img == null else img.get_height())
    return out

func _heights_ok(sheets: Array, limit: int) -> bool:
    for h in _heights(sheets):
        if h > limit:
            return false
    return true

func _sheets_in(dir_path: String) -> Array:
    var out: Array = []
    var dir := DirAccess.open(dir_path)
    if dir == null:
        return out
    dir.list_dir_begin()
    var entry_name := dir.get_next()
    while entry_name != "":
        if not dir.current_is_dir() and (entry_name.ends_with(".png") or entry_name.ends_with(".webp")):
            out.append(dir_path + "/" + entry_name)
        entry_name = dir.get_next()
    dir.list_dir_end()
    return out

func _read_tres(path: String) -> Dictionary:
    var f := FileAccess.open(path, FileAccess.READ)
    var text := "" if f == null else f.get_as_text()
    var region := Rect2i()
    var m := RegEx.create_from_string("region = Rect2\\(([^)]+)\\)").search(text)
    if m != null:
        var parts := m.get_string(1).split(",")
        region = Rect2i(int(parts[0]), int(parts[1]), int(parts[2]), int(parts[3]))
    var atlas := ""
    var m2 := RegEx.create_from_string('path="([^"]+)"').search(text)
    if m2 != null:
        atlas = m2.get_string(1)
    return {"region": region, "atlas": atlas}

func _read_json(path: String) -> Dictionary:
    var f := FileAccess.open(path, FileAccess.READ)
    if f == null:
        return {}
    var parsed = JSON.parse_string(f.get_as_text())
    return parsed if parsed is Dictionary else {}

func _check(label: String, ok: bool, detail: String = "") -> void:
    checks += 1
    if ok:
        print("  PASS  ", label)
    else:
        failures.append(label + " " + detail)
        print("  FAIL  ", label, "   ", detail)

func _build_fixture() -> void:
    DirAccess.make_dir_recursive_absolute(FIXTURE)
    var stale := DirAccess.open(FIXTURE)
    if stale != null:
        stale.list_dir_begin()
        var stale_name := stale.get_next()
        while stale_name != "":
            if not stale.current_is_dir() and (stale_name.ends_with(".webp") or stale_name.ends_with(".png") or stale_name.ends_with(".tres")):
                DirAccess.remove_absolute(FIXTURE + "/" + stale_name)
            stale_name = stale.get_next()
        stale.list_dir_end()
    for file_name in [".atlas_packer.json"]:
        var file_path: String = FIXTURE + "/" + String(file_name)
        if FileAccess.file_exists(file_path):
            DirAccess.remove_absolute(file_path)
    var img_a := Image.create_empty(64, 64, false, Image.FORMAT_RGBA8)
    img_a.fill(Color(0, 1, 0, 1))
    img_a.fill_rect(Rect2i(0, 0, 32, 64), Color(1, 0, 0, 1))
    img_a.save_png(FIXTURE + "/sheet_a.png")
    var img_b := Image.create_empty(64, 64, false, Image.FORMAT_RGBA8)
    img_b.fill(Color(0, 0, 1, 1))
    img_b.save_png(FIXTURE + "/sheet_b.png")
    _write_tres("a1", "sheet_a.png", 0, 0, 32, 32)
    _write_tres("a2", "sheet_a.png", 32, 0, 32, 32)
    _write_tres("b1", "sheet_b.png", 0, 0, 64, 64)
    var f := FileAccess.open(FIXTURE + "/.atlas_packer.json", FileAccess.WRITE)
    f.store_string(JSON.stringify({"version": 1, "sheets": ["sheet_a.png", "sheet_b.png"]}))
    f.close()

func _write_tres(name: String, image: String, x: int, y: int, w: int, h: int) -> void:
    var text := '[gd_resource type="AtlasTexture" format=3]\n\n[ext_resource type="Texture2D" path="%s/%s" id="1_atlas"]\n\n[resource]\natlas = ExtResource("1_atlas")\nregion = Rect2(%d, %d, %d, %d)\n' % [FIXTURE_RES, image, x, y, w, h]
    var f := FileAccess.open(FIXTURE + "/" + name + ".tres", FileAccess.WRITE)
    f.store_string(text)
    f.close()

func _tmp(name: String) -> String:
    # The test files live inside the project, in a folder that is wiped
    # before every run.
    return ProjectSettings.globalize_path("res://tests/tmp/" + name)

func _cleanup_fixture() -> void:
    # The test leaves nothing behind in the project.
    _delete_tree(FIXTURE)

func _delete_tree(path: String) -> void:
    var dir := DirAccess.open(path)
    if dir == null:
        return
    dir.list_dir_begin()
    var entry_name := dir.get_next()
    while entry_name != "":
        var child := path + "/" + entry_name
        if dir.current_is_dir():
            _delete_tree(child)
        else:
            DirAccess.remove_absolute(child)
        entry_name = dir.get_next()
    dir.list_dir_end()
    # Hidden files are not listed, so the old sidecar is removed by name.
    DirAccess.remove_absolute(path + "/.atlas_packer.json")
    DirAccess.remove_absolute(path)
