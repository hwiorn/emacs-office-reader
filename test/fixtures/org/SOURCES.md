# Origin of the Org fixtures

All files here were written for emacs-office-reader.

- `sample.org`, `figure.png`: the export sample (see the design document).
- `controls-*.org`: fixtures for the fine-grained controls of the Org export
  (docs/specs/2026-12-12-org-export-design.md, "Fine-grained control").
  `controls-odt.org` and the `#+ATTR_ODT:` lines of the other fixtures use the
  syntax of org-mode-ox-odt (https://github.com/kjambunathan/org-mode-ox-odt,
  GPL-3.0-or-later), written from its manual (the `:list-table`, `:style`,
  `:p-style`, `:widths`, `:category` and `:width` examples and the `ODT_*` keywords).
  ox-odt ships no Org sample files, so none was copied; the fixtures contain no
  ox-odt code or text beyond keyword and attribute names.
