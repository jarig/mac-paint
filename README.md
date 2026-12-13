# mac-paint

Simple native Paint application for macOS (14+), built with SwiftUI (window content, tool bar, layer panel,
status bar) and an AppKit `NSView` canvas (mouse tracking, drawing, rulers, inline text editing).

## Features

- **Layers of objects and paint** – ordered layers hold editable objects (line, square, text, image,
  dimension) with stable IDs, plus a brush bitmap drawn beneath that layer's objects. Geometry is stored in
  document pixels, independent of zoom, scrolling and Retina scale.
- **Tools** (icon toolbar with tooltips, *Tools* menu, or single keys on the canvas):
  Select `V`, Brush `B`, Line `L`, Square `S`, Text `T`, Measure `M`.
  - Brush: raster painting into the active layer with three brush types – **Pencil** (hard, thin),
    **Brush** (soft, wide) and **Pen** (calligraphy nib whose width follows the stroke direction).
    Pick colours from the swatches or the colour well; *Width* sets the size. One undo step per stroke.
  - Line: drag endpoints; a live length label is shown while dragging.
  - Square: equal-sided, drag in any direction.
  - Text: click to insert, type, then `Esc` or click elsewhere to commit. Double-click a text with Select
    (or click it with the Text tool) to edit it again.
  - Measure: drag shows a live segment and length; on release it becomes a dimension line with an
    automatic length label (saved, exported, movable, undoable). The label keeps the unit it was created in.
  - Measure and plain lines stay editable: select one and drag an endpoint handle (`Shift` = 45°); the
    label follows the new length. Drag the body to move it.
  - Custom measure values: double-click a measure line or its label (or select it and press `Return`) and
    type any value, e.g. `2.5 m`. `Return` or clicking elsewhere commits, `Esc` cancels. The line keeps its
    drawn size; clearing the field (or typing the automatic value) restores the automatic length.
    Manually entered labels are marked with an orange outline and corner tab (on screen and in exports).
  - `Shift` constrains Line and Measure to 45° increments.
- **Units and scale** – `px` / `mm` / `cm` toolbar switch for rulers, live lengths and new dimension labels.
  For mm/cm a *1 px = …* field sets the drawing scale (default 1 px = 1 mm), e.g. `0.5 cm` for a plan at
  1 px = 5 mm. Rulers, the status bar, live lengths and every automatic measure label follow the scale
  (custom labels are kept); it is saved with the document and undoable. px always shows raw pixels; scale
  is not tied to DPI.
- **Selection** – click selects the topmost visible, unlocked object (thin lines have a small tolerance);
  drag to move, arrow keys nudge (`Shift` = 10 px), `Delete` removes.
- **Clipboard** – `⌘C`/`⌘X` write native editable data plus a PNG/TIFF fallback; `⌘V` pastes copies with
  fresh identities on the active layer. Bitmaps from other apps (e.g. screenshots) paste as image objects
  at their pixel size.
- **Rulers** – horizontal and vertical pixel rulers aligned to the document origin at every zoom/scroll.
- **Zoom** – windows open zoomed to fit the whole canvas (no scroll bars); `⌘=`/`⌘-`, `⌘0` actual size,
  `⌘9` zoom to fit.
- **Layers** – panel and *Layer* menu: new (`⇧⌘N`), rename (double-click the name or *Rename Layer…*),
  reorder (drag, arrows, `⌘[` / `⌘]`), hide (`⇧⌘H`), lock (`⇧⌘L`), delete. Drawing and pasting go to the
  active layer and are refused when it is hidden or locked. Hit testing follows paint order and skips
  hidden and locked layers.
- **Documents** – native `.macpaint` file (JSON: layers, object IDs, geometry, styles, text, embedded PNG
  images and layer paint, unit, scale). Older documents still open. One undo step per completed edit/drag, with redo. *File ▸ Export PNG…* (`⇧⌘E`) writes visible
  layers only, without guides or selection handles, and leaves the document editable.

Out of scope: DPI-based physical units, eraser/pixel retouching.

## Build and run

Requires Swift 6 (Xcode or just the Command Line Tools).

```sh
scripts/build-app.sh            # builds "build/Mac Paint.app"
open "build/Mac Paint.app"
```

The app icon is drawn in code: `scripts/make-icon.sh` regenerates `Resources/AppIcon.icns` from
`scripts/make-icon.swift`.

## Tests

```sh
scripts/test.sh                 # model tests (Swift Testing): clipboard identity, layer order,
                                # hit testing, measurement/units, dimensions, brushes, persistence, export
scripts/ui-test.sh              # launches the real app and runs the scripted end-to-end UI check
```

`scripts/ui-test.sh` starts the app with `--ui-test <dir>`; `Sources/MacPaint/UITestRunner.swift` then drives
the real document window with synthetic mouse/keyboard events and menu shortcuts (drawing, text editing, the
copy → paste twice → move → reselect workflow, external image paste, measurement and dimension labels at
100%/200%/scrolled, in px/mm/cm and at a custom scale, all three brushes, layers, save/close/reopen, export). It writes `report.txt` and window snapshots to the output directory
(default `build/ui-test`) and exits non-zero on failure. It uses the general pasteboard during the run and
restores its previous contents afterwards. XCUITest is not used because it requires a full Xcode install.
