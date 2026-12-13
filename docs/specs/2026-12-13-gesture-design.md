# Touch, click and gesture input: design (2026-12-13)

Request (user, 2026-12-13): "터치, 클릭, 제스쳐 등의 기능도 적용하도록 하자" -
touch, click and gesture support for every viewer (HWP, PDF, Word, spreadsheet,
slides, EPUB, comic books and `office-reader-image-mode`).

## Shape

One new library, `lisp/office-reader-gesture.el`, holds the machinery; its
sibling `lisp/office-reader-gesture-formats.el` holds what a gesture does in
the formats whose paging or zoom differ from the paged image viewers.  The
formats change in single lines only.

| Where | Change |
|---|---|
| `office-reader-core.el` | `office-reader--install-keymap` installs the gesture bindings into the keymap a buffer is about to use; the mode body arms the long press (`pre-command-hook`); the file is required at the end |
| `office-reader-pdf.el` | `office-reader-pdf-mouse-select` asks `office-reader-gesture-press` first (a touch press is followed by the gestures) and a plain click that hits no link falls back to `office-reader-gesture-tap` |
| `office-reader-epub.el` | a click that is not on a link falls back to `office-reader-gesture-tap` |
| `office-reader-deck.el` | the slide-show base keymap gets the gesture bindings |
| `office-reader-image.el` | `office-reader-image-mode-map` gets the gesture bindings |

### Precedence: formats first

`office-reader-gesture-install-map` binds a gesture event only when the keymap
does not bind it already (a bare `ignore` on `mouse-1` does not count).  So a
format's own click, double click, drag and wheel commands always win: PDF text
selection and form fields, grid cell drag, fill handle and borders, the double
click that edits a cell or shape text, deck shape drag, thumbnail drag
reorder, the comic magnifier.  Where a format's own command consumes the click
(PDF, EPUB links) it calls back into the gestures only when the click hit no
object of its own.

Gestures act only in read-only view mode (`buffer-read-only`), except the
pinch and the long press, which edit mode shares.  Keyboard bindings, Evil and
every existing command are untouched.

## What Emacs delivers

| Event | Source | Handled by |
|---|---|---|
| `(pinch POSN DX DY SCALE ANGLE)` | touchpad pinch on macOS NS, GTK/pgtk, X (SCALE is the ratio to the start of the sequence; DX DY relative units; DX = DY = ANGLE = 0 starts a sequence) | `office-reader-gesture-pinch` |
| `(touchscreen-begin/update/end ...)` | touch screens (GTK/pgtk, X, Android); `touch-screen.el` turns them into the events below | translation keymap of Emacs |
| `(touchscreen-pinch POSN SCALE DX DY RATIO-DIFF)` | two fingers (SCALE cumulative; DX DY pixels) | `office-reader-gesture-touch-pinch` |
| `(touchscreen-scroll WINDOW DX DY)` | one-finger drag where no `down-mouse-1` is bound at the touch (HWP, Word, EPUB, comic and slide views, images) | `office-reader-gesture-touch-scroll` |
| `(touchscreen-hold POSN)` | long press (`touch-screen-delay`) in the same case | `office-reader-gesture-long-press` |
| `down-mouse-1`, `mouse-movement`, `mouse-1` / `drag-mouse-1` | a touch where a `down-mouse-1` is bound (PDF, grid, slides in edit mode) is "simple translation": the touch becomes mouse events | the format's own command; PDF asks `office-reader-gesture-press`, others keep the mouse behaviour |
| `wheel-left` / `wheel-right` with `(DX . DY)` pixel deltas | two-finger touchpad scroll, tilt wheel (precision scrolling) | `office-reader-gesture-wheel-horizontal` |
| `mouse-1`, `double-mouse-1` | click, tap (no `down-mouse-1`), double click | `office-reader-gesture-tap`, `-double-tap` |

A touch that starts on a `down-mouse-1` command is a stream of mouse events;
the long press there cannot arrive as `touchscreen-hold`, so
`office-reader-gesture--arm-hold` (`pre-command-hook`) starts a timer for the
duration of `touch-screen-delay` and opens the context menu when the finger
has not moved.

## Behaviour

* **Tap / click zones** (`office-reader-gesture-zones`, width
  `office-reader-gesture-zone-width`): left = previous, right = next, middle =
  toggle the chrome (tool strip, mode line, tab line).  Reversed for manga
  (`office-reader-comic-rtl-p`) and for EPUB whose `dc:language` is written
  right to left.  A middle tap waits `office-reader-gesture-double-tap-delay`
  for a second tap.  Nothing happens off the page area, while text is
  selected (the tap then leaves the selection alone), in edit mode, or with
  `office-reader-gesture-enabled` nil.  Per format overrides:
  `office-reader-gesture-format-settings`.
* **Double tap / double click**: cycles `office-reader-gesture-fit-cycle`
  (fit page, fit width) where the format does not bind the double click
  itself; a spreadsheet and slide editing keep cell and shape text editing.
* **Swipe**: horizontal touchpad scroll (`wheel-left/right`) or a one-finger
  drag past `office-reader-gesture-swipe-threshold` turns the page, once per
  sequence, in reading order.  A page wider than the window pans instead.
  Vertical drag scrolls the page and turns once when it hits the edge.  In
  the continuous comic layout and in text views the vertical drag scrolls as
  before.
* **Pinch** (touchpad and two fingers): the page image is previewed through
  its `:scale` around the gesture centre, the real render happens when no
  event came for `office-reader-gesture-pinch-debounce` seconds, and the
  scroll position keeps the point under the centre.  Text views change the
  text size; the spreadsheet scales its columns; slides change the slide zoom;
  a comic leaves its fit.  Ctrl + wheel stays.  Two-finger motion pans.
* **Long press**: the context menu of `mouse-3`.
* **Format notes**: grid taps and drags select cells and ranges as before,
  two-finger drag and horizontal wheel pan (the grid's own wheel command),
  pinch scales the columns; slides turn with the zones and swipes, and in a
  slide show a click already advances (PowerPoint) while sideways swipes go
  back and forth; images swipe to the next and previous image of the folder
  and pinch through `image-increase-size`.
* **Photos and drawings** (`office-reader-photo`, `office-reader-vector`) have one viewport the engine renders, so no page tap zones or swipes: pinch zooms around the gesture centre (the engine re-renders), sideways wheel and two-finger drag pan, a double click toggles fit window / fit width (photo) or fit / 100% (drawing), long press opens the context menu; a one-finger drag stays with the active tool.
* **Touch text selection** in PDF is off by default (a one-finger drag pans
  and swipes); `office-reader-gesture-touch-select` restores mouse behaviour.

## Verified how

ERT (`test/office-reader-gesture-test.el`) sends synthetic events built as
Emacs delivers them, through each buffer's key binding, to real fixture
documents; GUI Emacs smoke script `test/gui/gesture-smoke.el` feeds events in a
real NS frame.  Only the macOS NS pinch and wheel paths are driven by a real
frame; GTK, X and Android deliveries follow the manual and `touch-screen.el`
and are covered synthetically.
