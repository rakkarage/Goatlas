extends Node

var FIXTURE := ""
var FIXTURE_RES := ""

var failures: Array[String] = []
var checks := 0

func _ready() -> void:
    FIXTURE = _tmp("select")
    FIXTURE_RES = "res://tests/tmp/select"
    _build_fixture()
    var tool = load("res://atlas_packer.tscn").instantiate()
    add_child(tool)
    await get_tree().process_frame
    tool.get_node("%RootInput").text = FIXTURE_RES
    tool.call("_scan")
    _check("scan finds 1 sheet", tool.get("_groups").size() == 1, str(tool.get("_groups").size()))
    _check("scan finds 2 slices", tool.get("_entries").size() == 2, str(tool.get("_entries").size()))

    print("--- pack selected into a new sheet ---")
    tool.call("_select_all")
    tool.call("_pack_selected", FIXTURE + "/out/New.webp")
    await get_tree().process_frame
    await get_tree().process_frame
    var sheet := Image.load_from_file(FIXTURE + "/out/New.webp")
    _check("new sheet written", sheet != null)
    if sheet != null:
        _check("sheet holds both slices (66x32)", sheet.get_width() == 66 and sheet.get_height() == 32, "%dx%d" % [sheet.get_width(), sheet.get_height()])
        _check("a1 red at 0,0", sheet.get_pixel(0, 0).is_equal_approx(Color(1, 0, 0, 1)))
        _check("a2 green at 34,0", sheet.get_pixel(34, 0).is_equal_approx(Color(0, 1, 0, 1)))
    var info := _read_tres(FIXTURE + "/a1.tres")
    _check("a1 points at the new sheet", String(info["atlas"]) == "res://tests/tmp/select/out/New.webp", String(info["atlas"]))
    _check("a1 region is 0,0,32,32", info["region"] == Rect2i(0, 0, 32, 32), str(info["region"]))
    _check("the source sheet is untouched", FileAccess.file_exists(FIXTURE + "/sheet_a.png"))

    print("--- pack selected again: append below the target sheet ---")
    tool.call("_select_all")
    tool.call("_pack_selected", FIXTURE + "/out/New.webp")
    await get_tree().process_frame
    await get_tree().process_frame
    var grown := Image.load_from_file(FIXTURE + "/out/New.webp")
    _check("sheet grew", grown != null and grown.get_height() == 66, "0x0" if grown == null else "%dx%d" % [grown.get_width(), grown.get_height()])
    if grown != null:
        _check("a1 is now at 0,34", grown.get_pixel(0, 34).is_equal_approx(Color(1, 0, 0, 1)), str(grown.get_pixel(0, 34)))
        _check("a2 is now at 34,34", grown.get_pixel(34, 34).is_equal_approx(Color(0, 1, 0, 1)), str(grown.get_pixel(34, 34)))
    var info2 := _read_tres(FIXTURE + "/a1.tres")
    _check("a1 region moved to 0,34", info2["region"] == Rect2i(0, 34, 32, 32), str(info2["region"]))

    print("")
    if failures.is_empty():
        print("ALL %d CHECKS PASSED" % checks)
    else:
        print("%d of %d CHECKS FAILED:" % [failures.size(), checks])
        for f in failures:
            print("  - ", f)
    _cleanup_fixture()
    get_tree().quit(0 if failures.is_empty() else 1)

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

func _check(label: String, ok: bool, detail: String = "") -> void:
    checks += 1
    if ok:
        print("  PASS  ", label)
    else:
        failures.append(label + " " + detail)
        print("  FAIL  ", label, "   ", detail)

func _build_fixture() -> void:
    DirAccess.make_dir_recursive_absolute(FIXTURE + "/out")
    var stale := DirAccess.open(FIXTURE)
    if stale != null:
        stale.list_dir_begin()
        var stale_name := stale.get_next()
        while stale_name != "":
            if not stale.current_is_dir() and (stale_name.ends_with(".png") or stale_name.ends_with(".tres")):
                DirAccess.remove_absolute(FIXTURE + "/" + stale_name)
            stale_name = stale.get_next()
        stale.list_dir_end()
    var img := Image.create_empty(64, 64, false, Image.FORMAT_RGBA8)
    img.fill(Color(0, 1, 0, 1))
    img.fill_rect(Rect2i(0, 0, 32, 64), Color(1, 0, 0, 1))
    img.save_png(FIXTURE + "/sheet_a.png")
    _write_tres("a1", 0, 0, 32, 32)
    _write_tres("a2", 32, 0, 32, 32)

func _write_tres(name: String, x: int, y: int, w: int, h: int) -> void:
    var text := '[gd_resource type="AtlasTexture" format=3]\n\n[ext_resource type="Texture2D" path="%s/sheet_a.png" id="1_atlas"]\n\n[resource]\natlas = ExtResource("1_atlas")\nregion = Rect2(%d, %d, %d, %d)\n' % [FIXTURE_RES, x, y, w, h]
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
