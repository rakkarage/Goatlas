extends Node

var FIXTURE := ""
var FIXTURE_RES := ""

var failures: Array[String] = []
var checks := 0

func _ready() -> void:
    FIXTURE = _tmp("pack")
    FIXTURE_RES = "res://tests/tmp/pack"
    _build_fixture()
    var tool = load("res://atlas_packer.tscn").instantiate()
    add_child(tool)
    await get_tree().process_frame
    var out_dir := FIXTURE + "/out"

    print("--- pack images (one sheet) ---")
    tool.set("_output_mode", 0)
    var files: Array[String] = [FIXTURE + "/a.png", FIXTURE + "/b.png", FIXTURE + "/c.png"]
    tool.call("_pack_images", files, out_dir + "/Packed.webp")
    await get_tree().process_frame
    var sheet := Image.load_from_file(out_dir + "/Packed.webp")
    _check("sheet written", sheet != null)
    if sheet != null:
        _check("sheet is one row (164x64)", sheet.get_width() == 164 and sheet.get_height() == 64, "%dx%d" % [sheet.get_width(), sheet.get_height()])
        _check("a is red at 0,0", sheet.get_pixel(0, 0).is_equal_approx(Color(1, 0, 0, 1)))
        _check("b is green at 66,0", sheet.get_pixel(66, 0).is_equal_approx(Color(0, 1, 0, 1)))
        _check("c is blue at 132,0", sheet.get_pixel(132, 0).is_equal_approx(Color(0, 0, 1, 1)))
    _check("a.tres written", FileAccess.file_exists(out_dir + "/a.tres"))
    _check("b.tres written", FileAccess.file_exists(out_dir + "/b.tres"))
    _check("c.tres written", FileAccess.file_exists(out_dir + "/c.tres"))
    var info := _read_tres(out_dir + "/b.tres")
    _check("b.tres points at the sheet", String(info["atlas"]) == "res://tests/tmp/pack/out/Packed.webp", String(info["atlas"]))
    _check("b.tres region is 66,0,64,64", info["region"] == Rect2i(66, 0, 64, 64), str(info["region"]))

    print("--- pack images again: our own sheet is skipped ---")
    var mixed: Array[String] = [out_dir + "/Packed.webp", FIXTURE + "/a.png"]
    tool.call("_pack_images", mixed, out_dir + "/Packed2.webp")
    await get_tree().process_frame
    var sheet2 := Image.load_from_file(out_dir + "/Packed2.webp")
    _check("only the loose image was packed", sheet2 != null and sheet2.get_width() == 64 and sheet2.get_height() == 64,
        "0x0" if sheet2 == null else "%dx%d" % [sheet2.get_width(), sheet2.get_height()])

    print("--- size limit 64x64: three sheets ---")
    for name in ["Packed3.webp", "Packed3_2.webp", "Packed3_3.webp", "Packed3.tres"]:
        if FileAccess.file_exists(out_dir + "/" + name):
            DirAccess.remove_absolute(out_dir + "/" + name)
    tool.call("_on_sheet_width_changed", 64.0)
    tool.call("_on_sheet_height_changed", 64.0)
    tool.call("_pack_images", files, out_dir + "/Packed3.webp")
    await get_tree().process_frame
    _check("sheet 1 written", FileAccess.file_exists(out_dir + "/Packed3.webp"))
    _check("sheet 2 written", FileAccess.file_exists(out_dir + "/Packed3_2.webp"))
    _check("sheet 3 written", FileAccess.file_exists(out_dir + "/Packed3_3.webp"))
    _check("no sheet is taller than 64", _max_height(out_dir) <= 64, str(_max_height(out_dir)))

    print("--- sprite frames over three sheets ---")
    for name in ["Frames.webp", "Frames_2.webp", "Frames_3.webp", "Frames.tres"]:
        if FileAccess.file_exists(out_dir + "/" + name):
            DirAccess.remove_absolute(out_dir + "/" + name)
    tool.set("_output_mode", 1)
    tool.call("_pack_images", files, out_dir + "/Frames.webp")
    await get_tree().process_frame
    var frames_text := _read_text(out_dir + "/Frames.tres")
    _check("SpriteFrames written", frames_text.contains("SpriteFrames"))
    _check("it holds 3 frames", frames_text.count("AtlasTexture_") >= 3, str(frames_text.count("AtlasTexture_")))
    _check("it references 3 sheets", frames_text.count("ExtResource(") == 3, str(frames_text.count("ExtResource(")))

    print("")
    if failures.is_empty():
        print("ALL %d CHECKS PASSED" % checks)
    else:
        print("%d of %d CHECKS FAILED:" % [failures.size(), checks])
        for f in failures:
            print("  - ", f)
    _cleanup_fixture()
    get_tree().quit(0 if failures.is_empty() else 1)

func _max_height(dir_path: String) -> int:
    var top := 0
    for name in ["Frames.webp", "Frames_2.webp", "Frames_3.webp", "Packed3.webp", "Packed3_2.webp", "Packed3_3.webp"]:
        var img := Image.load_from_file(dir_path + "/" + name)
        if img != null:
            top = maxi(top, img.get_height())
    return top

func _read_tres(path: String) -> Dictionary:
    var text := _read_text(path)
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

func _read_text(path: String) -> String:
    var f := FileAccess.open(path, FileAccess.READ)
    return "" if f == null else f.get_as_text()

func _check(label: String, ok: bool, detail: String = "") -> void:
    checks += 1
    if ok:
        print("  PASS  ", label)
    else:
        failures.append(label + " " + detail)
        print("  FAIL  ", label, "   ", detail)

func _build_fixture() -> void:
    DirAccess.make_dir_recursive_absolute(FIXTURE + "/out")
    var stale := DirAccess.open(FIXTURE + "/out")
    if stale != null:
        stale.list_dir_begin()
        var stale_name := stale.get_next()
        while stale_name != "":
            if not stale.current_is_dir():
                DirAccess.remove_absolute(FIXTURE + "/out/" + stale_name)
            stale_name = stale.get_next()
        stale.list_dir_end()
    for name in ["a.png", "b.png", "c.png"]:
        var img := Image.create_empty(64, 64, false, Image.FORMAT_RGBA8)
        if name == "a.png":
            img.fill(Color(1, 0, 0, 1))
        elif name == "b.png":
            img.fill(Color(0, 1, 0, 1))
        else:
            img.fill(Color(0, 0, 1, 1))
            img.resize(32, 32)
        img.save_png(FIXTURE + "/" + name)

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
