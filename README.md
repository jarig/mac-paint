# mac-paint

Simple native Paint application for macOS (14+), built with SwiftUI (window content, tool bar, layer panel,
status bar) and an AppKit `NSView` canvas (mouse tracking, drawing, rulers, inline text editing).

## Features

- **Objects, not pixels** – ordered layers hold editable objects (line, square, text, image) with stable IDs.
  Geometry is stored in document pixels, independent of zoom, scrolling and Retina scale.
- **Tools** (toolbar, *Tools* menu, or single keys on the canvas):
  Select `V`, Line `L`, Square `S`, Text `T`, Measure `M`.
  - Line: drag endpoints; a live length label is shown while dragging.
  - Square: equal-sided, drag in any direction.
  - Text: click to insert, type, then `Esc` or click elsewhere to commit. Double-click a text with Select
    (or click it with the Text tool) to edit it again.
  - Measure: drag to show a temporary segment and its length (not saved, not exported).
  - `Shift` constrains Line and Measure to 45° increments.
- **Selection** – click selects the topmost visible, unlocked object (thin lines have a small tolerance);
  drag to move, arrow keys nudge (`Shift` = 10 px), `Delete` removes.
- **Clipboard** – `⌘C`/`⌘X` write native editable data plus a PNG/TIFF fallback; `⌘V` pastes copies with
  fresh identities on the active layer. Bitmaps from other apps (e.g. screenshots) paste as image objects
  at their pixel size.
- **Rulers** – horizontal and vertical pixel rulers aligned to the document origin at every zoom/scroll.
- **Layers** – panel and *Layer* menu: new (`⇧⌘N`), rename (double-click the name or *Rename Layer…*),
  reorder (drag, arrows, `⌘[` / `⌘]`), hide (`⇧⌘H`), lock (`⇧⌘L`), delete. Drawing and pasting go to the
  active layer and are refused when it is hidden or locked. Hit testing follows paint order and skips
  hidden and locked layers.
- **Documents** – native `.macpaint` file (JSON: layers, object IDs, geometry, styles, text, embedded PNG
  images). One undo step per completed edit/drag, with redo. *File ▸ Export PNG…* (`⇧⌘E`) writes visible
  layers only, without guides or selection handles, and leaves the document editable.

Out of scope: physical units, freehand brushes, pixel retouching.

## Build and run

Requires Swift 6 (Xcode or just the Command Line Tools).

```sh
scripts/build-app.sh            # builds "build/Mac Paint.app"
open "build/Mac Paint.app"
```

## Tests

```sh
scripts/test.sh                 # model tests (Swift Testing): clipboard identity, layer order,
                                # hit testing, measurement, persistence, export
scripts/ui-test.sh              # launches the real app and runs the scripted end-to-end UI check
```

`scripts/ui-test.sh` starts the app with `--ui-test <dir>`; `Sources/MacPaint/UITestRunner.swift` then drives
the real document window with synthetic mouse/keyboard events and menu shortcuts (drawing, text editing, the
copy → paste twice → move → reselect workflow, external image paste, measurement at 100%/200%/scrolled,
layers, save/close/reopen, export). It writes `report.txt` and window snapshots to the output directory
(default `build/ui-test`) and exits non-zero on failure. It uses the general pasteboard during the run and
restores its previous contents afterwards. XCUITest is not used because it requires a full Xcode install.
