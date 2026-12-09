# AtlasPacker

Maps and packs Godot `AtlasTexture` resources: shows where every slice sits on
its source image, packs slices into sheets, and merges sheets into one.

## Install

Drop the two files into your project:

- `atlas_packer.gd`
- `atlas_packer.tscn`

Open `atlas_packer.tscn` and press **F5** (or run it as the main scene). The
tool works on a folder anywhere on disk, not only inside the project.

## The short version

1. Put the folder with your `.tres` slices in **Root**, press **Scan**.
2. Press **Snap Together**.

That is it. Every sheet that was scanned is merged into one sheet, every
`.tres` follows its slice, and the sheets that are left empty are removed.

## Snap Together

The button that answers "I made two atlases, now put them together".

- The merged sheet is written as **Atlas.webp** next to the sheets it replaces
  (`Atlas_2.webp`, `Atlas_3.webp`, ... when the name is taken). It never
  overwrites a sheet that something still points at.
- Every `.tres` is rewritten to point at the sheet its slice landed on, with
  the region it landed on.
- The sheets that were merged away are removed -- but only the ones nothing
  points at any more. A sheet that is still in use is kept and named in the
  status line.
- Two slices that show the same part of the same image are the same pixels, so
  they are copied once and both `.tres` point at that one copy.
- The size limits below apply, so the merged sheet can be a clean 1024x1024.

## Clean Up

The same clean-up on demand: every sheet that nothing points at any more is
removed, the rest is left alone.

## No more .atlas_packer.json

The tool used to write `.atlas_packer.json` into your folder. It existed only
to remember which sheets the tool had produced, so a sheet was never packed
into another sheet -- and every user had to delete that file by hand.

Now:

- The list lives in the app's own data folder
  (`user://atlas_packer_registry.json`), so **your project folder stays
  clean**. Nothing is written into it.
- Old `.atlas_packer.json` files are picked up on the next **Scan**: their
  contents move into the app data and the file is **removed from your
  project**.
- The rule still holds across sessions: a sheet this tool packed is never
  packed into another sheet.

## Sheet sizes

| Control | What it does |
| --- | --- |
| **Width** | How wide a sheet may grow before it wraps to the next row. |
| **Height** | How tall a sheet may grow. 0 means the sheet grows downwards. |
| **Size** | One click presets: 512x512, 1024x1024, 2048x2048, 4096x4096. |

What does not fit in the box goes into the next sheet (`Atlas_2.webp`,
`Atlas_3.webp`, ...). Every `.tres` points at the sheet its slice actually
landed on, so a 1024x1024 atlas stays 1024x1024.

The same limits apply to **Snap Together**, **Pack** and **Pack Images**. The
SpriteFrames file spans several sheets when the content does not fit one.

## The buttons

| Button | What it does |
| --- | --- |
| **Scan** | Find the `AtlasTexture` `.tres` files under Root and show their slices. |
| **Snap Together** | Merge every sheet that was scanned into one sheet. |
| **Clean Up** | Remove the sheets that nothing points at any more. |
| **Pack...** | Pack the selected slices into a sheet. Click a sheet in the canvas first to add them to that sheet instead of a new one. |
| **Pack Images...** | Pack loose images into a sheet. Output mode decides what is written: one `.tres` per tile, one SpriteFrames file, the sheet alone, or the images separated. |
| **Unpack** | Write the selected slices out as separate images. |
| **Select All / Clear** | Selection. |
| **Fit** | Fit the view to the canvas. |

## Shortcuts and drag and drop

| Key | Action |
| --- | --- |
| `Ctrl+A` | Select all slices |
| `Ctrl+D` | Clear the selection |
| `Ctrl+S` | Snap Together |
| `Ctrl+P` | Pack |
| `Esc` | Clear the selection |

Dragging files onto the window works too: drop images to pack them, drop a
folder or a `.tres` file to scan it.

## Tests

The tests run headless and check the real thing: that the merged sheet holds
the right pixels, that the `.tres` point at it, that the old sheets are gone,
that the sidecar is moved out of the project, and that the size limits hold.

```sh
godot --headless --path . res://tests/test_main.tscn     # scan, snap, clean up
godot --headless --path . res://tests/test_pack.tscn     # pack images, sprite frames
godot --headless --path . res://tests/test_select.tscn  # pack selected, append to target
```

They write their fixtures into `tests/tmp/` and wipe them before and after
every run.
