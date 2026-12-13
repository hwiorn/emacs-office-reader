# test/fixtures/photo

Every file is the same 320x240 picture made with the photocraft engine through
`office-reader-photo-dyn` (no outside image): a sky-blue background, a red
rectangle layer, a green ellipse layer at 80 % opacity and a hidden empty layer
("Hidden note").  Layered formats (`sample.psd`, `sample.pcraft`, `sample.ora`,
`layered.tif`) keep the four layers; `sample.png`, `.jpg`, `.webp`, `.gif` and
`flat.tif` are flat.  Regenerate with `office-reader-photo-dyn-new`, the
commands `tools.setColors`, `select.rect`, `edit.fillForeground`,
`layer.new.layer`, `layer.setProps` and `office-reader-photo-dyn-save`.
