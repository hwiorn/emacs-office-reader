# Command map conventions

The command map is the single source for every way a user reaches a command:
key bindings (Emacs, macOS Office, CUA, Hancom, Evil), the menu bar, the
header-line tool strip, transient menus, context menus and Embark actions.
Spec: `docs/specs/2026-12-11-office-reader-design.md` (Interface decisions).

## Files

| Path | Content | Authored by |
|---|---|---|
| `command-map/engines/<format>.json` | Engine catalog snapshot (`source`, `rev`, `commands[]` with engine `id`, `label`, `menu` (array of strings), `shortcut`, `shortcut_mac`, `params` (string or null), `mutates` (`true`/`false` from the engine, `null` when the engine does not say)) | generated from the engine at a pinned rev; never hand-edited |
| `command-map/<format>.eld` | The map rows for one format | hand-authored (this convention) |
| `command-map/targets.eld` | Context/Embark target vocabulary per format | hand-authored |

Formats: `hwp`, `word`, `pdf`, `epub`, `grid`, `deck`, `vector`. `hwp` covers HWP and
HWPX; `word` covers DOCX (and read-only DOC); `grid` covers XLSX/CSV.

## Row schema (`<format>.eld`)

A `.eld` file holds one Lisp list of plists, one plist per command:

```elisp
(:id "format.bold"            ; engine command id, or "ui.<name>" for Emacs-side commands
 :ko "굵게"                    ; Korean label (required)
 :en "Bold"                   ; English label; omit to use the engine label
 :menu ("Home" "Font")        ; menu-bar path; omit to use the engine menu path
 :keys (:emacs "C-c C-b"      ; plain Emacs binding in the mode map (optional)
        :mac "s-b"            ; macOS Office key via Cmd (optional)
        :cua "C-b"            ; Office key when CUA mode is on (optional)
        :office "<f4>"        ; non-conflicting Office key bound as-is (optional)
        :hancom "M-l"         ; Hancom Office key, hwp only (optional)
        :show ("SPC" "n"))    ; slide-show keymap, deck only (optional)
 :evil (:normal "g b" :visual "g b") ; key-valid-p syntax: space-separated
 :context (text selection table-cell) ; right-click targets (symbols from targets.eld)
 :embark (text-range)         ; Embark target types (symbols from targets.eld)
 :strip t                     ; show in the header-line tool strip
 :mode edit)                  ; view | edit | both: where the command is offered
```

Rules:
- Every engine command id in `engines/<format>.json` appears exactly once.
  A command intentionally not offered (engine-internal, test-only, superseded
  by an Emacs feature) is listed with `:hidden "<reason>"` instead of keys;
  a hidden row carries no `:keys`, `:evil`, `:context`, `:embark`, `:strip`
  or `:menu` (the validator reports `hidden-with-surface`).
- An engine id wins over the `ui.` convention: pdfcraft's own `ui.dock.reset`
  is an engine row. Emacs-side ids must never reuse an engine id (the
  validator reports it as a duplicate row).
- `ui.*` rows are Emacs-side commands (page navigation, zoom, view toggles,
  read/edit toggle, undo-history list, slide-show controls, EPUB source/preview).
- A layer's value is one key string or a list of key strings (several keys
  for one command, e.g. PowerPoint's next-slide keys).
- Key strings must satisfy `key-valid-p` (canonical `kbd` syntax: keys separated by spaces, e.g. "g b", "C-c C-b", "S-<f3>"). Within one format and one keymap layer
  (`:emacs`+`:mac`+`:office`, `:cua`, `:hancom`, `:show`, each Evil state) a key is bound
  at most once per keymap: view and edit keymaps are separate (edit does not
  inherit view), so a `:mode view` row and a `:mode edit` row may share a key;
  a row without `:mode` or with `both` counts in both keymaps.
- `:context` lists every target where Office shows the command on right-click.
  A command applicable to a target but not in Office's menu for it is still
  listed when the user would look for it there (e.g. table commands on
  `table-cell`).
- `:embark` mirrors `:context` for targets that are Embark target types; omit
  when identical.
- `:mode` defaults to `edit` for engine commands whose catalog entry has
  `mutates: true`, `both` otherwise (including `mutates: null` and `ui.*` rows).
- A visible row must be reachable: at least one key in a known layer, a
  context/Embark target, the tool strip, or a menu path (its own or the
  engine's). An empty layer such as `(:emacs nil)` does not count.
- `:evil` states are `:normal :visual :motion :insert :emacs :operator
  :replace`; any other state is reported as `unknown-layer`.
- `:view` keys bind in the view keymap only (sharing its main layer for
  clashes), so a row that also works while editing can carry the one-letter
  reading keys the other paged formats use (`0`, `t`, `o` ...).
- `:hancom` is allowed only in `hwp` and `:show` only in `deck` (the
  validator reports `layer-not-allowed`).

## Key conventions

- Emacs keys that already work (`C-f`, `C-n`, `C-s`, `C-x C-s`, `C-/` …) keep
  their Emacs meaning; the map rebinds them only to route the same meaning to
  the engine (e.g. `C-/` -> `edit.undo`).
- macOS Office keys go on Cmd (`s-`): `s-c s-v s-x s-z s-Z s-y s-s s-b s-i
  s-u s-f s-a s-> s-<` etc. (shifted keys use the shifted character, e.g. `s-Z`, `s->`; `key-valid-p` rejects `s-S-z`, and the validator reports `S-s-z` as `shift-super-letter`). Take them from the engine's `shortcut_mac`
  (or `shortcut` where it reads `Cmd+`), translated to `kbd` syntax.
- Office keys that do not clash with Emacs are bound as-is in `:office`:
  `<f2> <f4> <f5> <f7> S-<f3> <tab> <backtab> S-<arrows> C-<arrows> <home>
  <end> <prior> <next> <delete> <escape> C-; M-= C-<return> S-<return>`.
- CUA layer (`:cua`, off by default, Linux/Windows): the Windows Office Ctrl key.
- Slide-show layer (`:show`, deck only): the keymap active while presenting;
  PowerPoint keys (SPC/n/RET/arrows next, DEL/p previous, b/w black/white,
  number+RET jump, Esc end) without clashing with editing keys.
- Hancom layer (`:hancom`, hwp only): Hancom Office keys (`M-l` char shape,
  `M-t` para shape, `<f5>` cell block, …).
- Mode-specific commands without an Office key get `C-c C-<letter>`,
  `C-c <punct>` or `C-c <digit>`. `C-c <letter>` (a plain letter, alone or as
  a prefix) is reserved for users: never bind it in `:emacs`, `:mac` or
  `:office` (the validator reports `reserved-key`).
- Transient entry points: `C-c .` opens the format's ribbon transient
  (`?` in view mode and Evil motion state).

## Evil conventions

- View mode = motion state: `j`/`k` scroll, `J`/`K` and `]`/`[` page, `gg`/`G`,
  `/` `n` `N` search, `+`/`-`/`=` zoom, `o` outline, `m`/`'` bookmarks.
- Edit mode normal state: hjkl, `w b e`, `0 $`, `{ }` drive the engine caret;
  `d c y` + motion act on engine ranges; `u`/`C-r` undo/redo; `x` deletes a
  character (grid: clears the cell); `p` pastes.
- Insert state types on the page; visual state is an engine selection;
  visual block (`C-v`) is a table cell block / grid range.
- Grid: hjkl cell move, `i`/`a`/`<f2>` edit cell, `v` range.
- Deck: `<tab>` cycles shapes, hjkl moves the selected shape, `H J K L` fine move.
- Format commands in Evil normal/visual use the `g` and `z` prefixes or the
  leader-free `C-c` keys; do not shadow standard vim operators.

## Labels

- `:ko` is the Korean Office/Hancom term users know (e.g. "굵게", "셀 병합",
  "글자 모양", "슬라이드 쇼 시작"). Prefer the Microsoft Office Korean UI term;
  for hwp prefer the Hancom term.
