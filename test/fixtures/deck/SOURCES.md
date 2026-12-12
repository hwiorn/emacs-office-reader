# Deck fixtures

| file | origin | licence |
|---|---|---|
| `sample.pptx` | deckcraft's sample presentation (`deckcraft_engine::sample::open_sample`, 8 slides, 3 sections) saved as PPTX by `rust/deck-dyn/src/tests.rs`, which rewrites it only when missing | MIT OR Apache-2.0 (deckcraft) |
| `old-talk.pps` | deckcraft's legacy PowerPoint test file | MIT OR Apache-2.0 (deckcraft) |

deckcraft keeps no PPTX fixtures in its repository: its tests build presentations in code.  The
ported tests do the same, through engine commands, so no further fixture was copied.
