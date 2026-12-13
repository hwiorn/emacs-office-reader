# Touch and mouse-only operation: design (2026-12-13)

Request (user, 2026-12-13): the package is used on tablets and keyboard-less
or mouse-only machines (UMPC and the like) where typing is hard.  Every core
workflow must be completable with touch or mouse alone.

Nothing here is on by default: `office-reader-touch-mode` is a global minor
mode that is only ever offered, and keyboard behaviour, Evil and the format
files are unchanged.  The touch layer talks to the formats through the
command map and the keymaps they already have.

## Files

| File | Contents |
|---|---|
| `lisp/office-reader-touch.el` | the minor mode, the header-line controls, the long press, the mode-line pickers, prompts, the formula bar buttons, the offer, the table of rows a pointer reaches |
| `lisp/office-reader-commands.el` | `office-reader-commands-strip-filter`: one hook in `office-reader-commands-tool-strip` |
| `lisp/office-reader-command-map.el` | `office-reader-command-map-mouse-unreachable`: rows no menu, context menu, strip or other control reaches |
| `lisp/office-reader-dialog.el` | touch-sized buttons, number steppers and radio choices when touch mode is on |
| `lisp/office-reader.el` | an autoload of the mode and a `require` after the core loads |
| `test/office-reader-touch-test.el` | ERT tests with synthetic mouse and touch events |
| `test/gui/office-reader-touch-gui-smoke.el` | the same flows in a graphical Emacs through the real command loop |

## What touch events turn into

`touch-screen.el` (Emacs 30+) translates a tap into `down-mouse-1` and
`mouse-1`, a tap on the header line into `[header-line mouse-1]`, a tap on a
link into `mouse-2`, a long press into `touchscreen-hold` (selecting a word,
by default), a drag into scroll events and a two-finger drag into
`touchscreen-pinch`.  So a text property keymap on a header-line button, a
`:local-map` on a mode-line field and the buffers' own mouse bindings already
work for a finger.  What is missing is size, a context menu on a long press,
pickers instead of typing, and an answer for each command that only has keys.

## Roles

The command maps name one action differently per format (`ui.next-page`,
`ui.page-next`, `ui.page-prev`, `slide.next`, `ui.page-down`).
`office-reader-touch--role-ids` lists, per role (prev, next, zoom-in, find,
edit, undo, save, ...), the ids that can fill it; a format's role is the first
id it has.  The controls, the pickers and the reachability check all go
through that table, so a format shows exactly the controls it has rows for and
a role id that names no row fails a test.

| Control | Role ids it resolves to (first match) |
|---|---|
| prev / next | `ui.previous-page`, `ui.page-previous`, `ui.page-prev`, `slide.previous`, `ui.page-up` / ... |
| zoom, fit | `ui.zoom-in`, `ui.zoom-in-quick`, `view:zoom-in`, `ui.font-size-increase` ... |
| find | `edit.find`, `edit:find`, `ui.search-book`, `text.find`, `ui.isearch-forward` |
| edit, undo, redo, save, save as, print, close | `ui.toggle-read-only`, `edit.undo` ..., `file.save` ..., `file.saveAs` ..., `file.print` ..., `ui.quit-window` ... |
| contents, bookmarks | `ui.toc-sidebar`, `ui.bookmarks-sidebar` / `ui.bookmark-list` |
| mark | `ui.annotate-highlight`, `comment.highlight`, `format.highlight` |
| show | `show.fromStart` |
| cell | `ui.cell-edit-start` (shows the on-screen keyboard) |

## Header-line controls

`office-reader-commands-strip-filter` receives the tool strip text (nil when
`office-reader-tool-strip` is nil) and returns what the header line shows.
Touch mode returns the controls, then the strip with the
`office-reader-touch-button` face (height 1.4, a raised box) added.  A control
is a propertized string with a `keymap` whose `[header-line mouse-1]` runs the
role's command and a `help-echo` of `touch:ROLE`, so tests find a button by its
help text.  The spreadsheet moves the strip to the tab line and re-targets the
click; the controls pass through that unchanged.  Controls whose row does not
apply in the current state (undo while reading) are shaded.

The menu button pops up `(mouse-menu-bar-map)`, which holds the per-tab menus
the command map builds; the context button runs the command bound to
`down-mouse-3`; the palette button is `office-reader-command-palette`.

## Narrow windows: the More control

A header line does not wrap, so on a tablet in portrait the controls would be
cut off.  `office-reader-touch--split-roles` measures each control in pixels
(`string-pixel-width`, cached per label and character height) against the
width of the window that shows the buffer and keeps as many as fit, in the
order of `office-reader-touch--controls`, which puts menu bar, palette,
page, zoom, find, edit, undo/redo, save and close first.  The rest sit behind
a final "≫" control (`touch:more`) that pops up a menu of them, followed by a
"Tools" submenu with the buttons of the format's tool strip: the controls
take the header line first, so the strip (brush, pen, rectangle ...) is mostly
out of sight and needs a way in.  "≫" therefore shows whenever the format has
a strip; on a wide window it holds only the tools.

## Photo and vector

Both formats set up their header line through `office-reader-commands-setup-buffer`,
so they get the controls without code of their own: zoom, fit, edit, undo, redo,
save, save as, print and close resolve to their rows (`ui.zoom-in`,
`ui.fit-window`, `document.save`, ...), and vector's `document.open` is the
Open control.  Their tool strips (tools, adjustments) follow the controls.  A
single image has no pages, so its mode line gets the zoom picker but no page
field to tap; the zoom picker of each format ends in its own "set the
percentage" command.  Pinch, pan and the fit toggle belong to the gesture
layer.

## Gesture layer

`office-reader-gesture.el` binds `touchscreen-hold` in the view and edit keymaps
and arms a timer for formats with their own press handler, both ending in
`office-reader-gesture-long-press`.  While touch mode is on, that function is
overridden by `office-reader-touch-hold` (selection, then context menu) and
the hold marks the gesture layer's `--held` flag so the release is not taken
for a tap.  `office-reader-gesture-zone-width` is set when the mode comes on
and when the gesture file loads later.

## Long press

`touchscreen-hold` in the touch mode map, active only in document buffers, a
slide show and Dired buffers with `office-reader-dired-mode`:

1. A document: when the buffer's map binds `S-down-mouse-1` or
   `double-mouse-1` to a `...mouse-extend-selection` / `...mouse-select-word`
   command and the document allows selecting, a long press extends the
   selection (when one exists) or selects the word.  A long press on a second
   spot therefore selects a range.
2. The command bound to `down-mouse-3` at the press runs with a synthetic
   `down-mouse-3` event as `last-input-event`, so the format's own context menu
   (page, selection, table cell, chart, slide object ...) opens exactly as with
   mouse-3.
3. A slide show: a menu of next, previous, first, last, go to, all slides,
   black, white, pen, highlighter, laser, eraser, erase all and end show.
4. Dired: `context-menu-open` as `mouse-3`, which includes the office-reader
   actions of `office-reader-dired-context-menu`.

## Mode-line pickers

The mode-line text of each format is post-processed (`:filter-return` advice
on the four functions that build it): the field with a zoom click binding
becomes the zoom menu (zoom out, zoom in, fit width, fit height, reset, a
percentage), every other field without a click binding becomes the page menu
(first, previous, next, last, go to, copy page text).  Fields that already have
their own click (the spreadsheet statistics) keep it.

## Prompts

`minibuffer-setup-hook` shows the on-screen keyboard
(`frame-toggle-on-screen-keyboard` where `fboundp`) and, for a prompt with a
completion table, the `*Completions*` list, whose candidates a tap chooses.
This applies to prompts started from a document or an office-reader Dired
buffer only.  `y-or-n-p` and `read-file-name` already use dialogs when the
command came from a mouse event.

## Spreadsheet

The formula bar window is a single line, so it has no room for a header line of
buttons.  While a cell is being edited (`office-reader-grid-editing-p`) the
grid's tab line leads with OK, move down / right / up / left, line break and
Cancel (`office-reader-touch--editing-controls`: the `ui.cell-commit*`,
`ui.cell-newline` and `ui.cell-cancel` rows), ahead of the other controls so
they never fall behind More.  Tapping a cell selects it (the grid's own
`down-mouse-1`), Edit makes the workbook editable, Cell opens the editor with
the on-screen keyboard.

## Parameter forms

With touch mode on, `office-reader-dialog` buttons use the touch face and
spaced labels, numbers get `-` / `+` buttons that add 1 and run the same
notification (and so the live preview) as typing, and enums and booleans
become radio buttons instead of a pop-up menu.

## Reachability by mouse

`office-reader-command-map-mouse-unreachable ROWS ENGINE COVERED-P` lists the
visible rows that are on no menu-bar menu (`:menu` or the engine's menu), no
context menu (`:context`) and not on the strip, and which `COVERED-P` does not
answer for.  `office-reader-touch-mouse-covered-p` answers with:

- ids filling a control or picker role (`office-reader-touch-role-ids`);
- the palette, ribbon and context-menu rows, which the three buttons are;
- the editing controls of the spreadsheet;
- `office-reader-touch--pointer-ids`: regexps of rows a keyboard drives for
  which a pointer gesture or the on-screen keyboard does the same job, each
  with the gesture (caret and selection motion: tap, drag, long press; scroll
  keys: swipe; cell motion: tap a cell; nudge: drag the shape; fill: drag the
  handle; sheet next / previous: tap the tab).

`ort-every-command-map-row-is-reachable-by-mouse-or-touch` fails for every
format with a visible row that falls through; a stale gesture regexp that
matches no row fails too.  Every row is in addition reachable through the
palette button, whose candidates are tappable in `*Completions*`.

## Tap zones

`office-reader-gesture-zone-width` (office-reader-gesture.el) is set to
`office-reader-touch-zone-width` (0.4) while the mode is on and restored when
it is switched off.

## The offer

A variable watcher on `touch-screen-events-received` (and
`(eq system-type 'android)` at load) remembers that touch exists.  The next
time a window of a document or office-reader Dired buffer appears,
`x-popup-dialog` offers "Switch on touch mode / Not now / Do not ask again"
(a message on a terminal).  The last choice saves
`office-reader-touch-suggest` as nil.  Nothing switches the mode on without
that answer.

## Not covered

- The comic magnifier follows `mouse-movement`, which a finger does not
  produce; zoom and the strip's thumbnails replace it.
- Native pop-up menus are modal and cannot be clicked from a script; the
  tests and the GUI smoke take the menu's keymap and pick an item.
