# Upstream test port: wordcraft (Word) and rhwp (HWP) engines

Status: written 2026-12-12. Request: take the test cases of each engine repository and reflect them in this project's tests for the Word and HWP adapters.

## How to read this

- Every upstream test function is counted once. "Ported" means a scenario of the upstream test now runs through this project's own code and has a test named below. "Partial" means one part of the upstream scenario is ported (the part is named in the note). Everything else is "not ported", with the reason of its group.
- Rust tests drive `WordDoc` (rust/word-dyn/src/word.rs) and `HwpSession` (rust/hwp-dyn/src/session.rs), the adapter API the Emacs module calls. ERT tests drive the Emacs side: `office-reader-execute`, `office-reader-insert-text`, `save-buffer`, the visited mode buffer and the module functions.
- Method and its limit: the 7203 wordcraft and 3885 rhwp test functions of the pinned sources were listed by script (name and file). The ported ones were read in full. The rest were classified by crate, file and, for the engine command tests, by test name (a name that says view, print, proofing, dictionary, platform or UI is "no adapter surface"). A scenario hidden in an unread engine test is missed; the "Not ported but applicable" list names the families most likely to hide one.
- The rhwp crate on crates.io carries only the tests inside `src/`. The GitHub repository adds a `tests/` directory of 482 integration files; 14 of them (85 tests) were downloaded and read, the other 468 are known by file name only (`tests/` listing of edwardkim/rhwp) and are not counted as cases.
- Fixtures: wordcraft ships no binary fixtures besides the 30 validator calibration packages (crates/validate/corpus/calibration), which are copied; its own tests build their documents in code, and so do the ports. rhwp's fixtures are copied from samples/ and fuzz/corpus (26 small files). Origin, licence and hash of each: test/fixtures/word/SOURCES.md and test/fixtures/hwp/SOURCES.md; ATTRIBUTION has the summary line.

## Totals

| Source | Cases inventoried | Ported | Partial | Not ported | Of which applicable (backlog) |
|---|---|---|---|---|---|
| wordcraft rev 56d7f3a (crates and apps) | 7203 | 29 | 8 | 7166 | 2678 |
| rhwp 0.9.2 (`src/` tests) | 3885 | 17 | 4 | 3864 | 769 |
| rhwp GitHub `tests/` files read (14 of 482) | 85 | 14 | 6 | 65 | n/a: see below |

New tests written for the port: Word 48 Rust tests (rust/word-dyn/tests/upstream_open.rs 17, upstream_edit.rs 13, upstream_objects.rs 18) and 28 ERT tests (test/office-reader-word-upstream-test.el); HWP 40 Rust tests (rust/hwp-dyn/tests/upstream_open.rs 15, upstream_hml.rs 13, upstream_edit.rs 12) and 16 ERT tests (test/office-reader-hwp-upstream-test.el). The tests are fewer than the mapped cases where one adapter scenario covers several upstream cases, and more where they run one scenario at both layers or are derived (below).

## Bugs the port found

- rust/word-dyn/src/word.rs `WordDoc::open`: a zero-byte `.docx` (what the file manager's "New Microsoft Word Document" leaves) was refused as "not a valid zip package: Could not find EOCD"; the engine's own `file.open` opens it as a blank document that saves back to the file (wordcraft #1384). Fixed by opening an empty file as `Session::normal_document()`. Test first: `a_zero_byte_docx_opens_blank_and_saves_back_to_the_same_path` failed, passes with the fix and fails again with the fix disabled (mutation check). The ERT test `orwu-an-empty-file-opens-as-a-blank-document-saved-back-to-it` covers the same through `find-file`.
- No other adapter bug: the other ports passed on the first correct run. Failures along the way were wrong test guesses, corrected from the observed behaviour and recorded here so they are not lost: the reader tolerates 22 of the 24 calibration packages with a structural defect (only "not a zip" and "malformed main part" are refused; the validator, not the reader, flags the rest); a table cell's first word is auto-capitalised on typing; `references.footnote` is refused outside the body (adapter message, by design); a field is an inline object, so its result is not body text; `format.state`, `review.comments` and `review.changes` opened through `office-reader-execute` pop a result buffer, so ERT tests read them with `office-reader-word--call`.
- Observation, not changed: the HWP viewer does not register `.hml` in `auto-mode-alist`, so an `.hml` file is opened by the module (by content) but not by `find-file`; saving an HML buffer would write HWP bytes under an `.hml` name. The module-level HML tests above cover reading.
- Observation, not changed: when a mode function fails (damaged file, three wrong passwords) Emacs reports it as a "File mode specification error" message and leaves a buffer without a document; the tests pin that (`office-reader--doc` is nil, the message names the engine's error).

## wordcraft by crate

| Group | Cases | Ported | Partial | Not ported | Why the rest is not ported |
|---|---|---|---|---|---|
| crates/engine: commands, typing, tests | 2143 | 29 | 8 | 2106 | applicable through `WordDoc::execute`; the rest is the backlog below |
| crates/engine: view, print, proofing, platform (by test name) | 108 | 0 | 0 | 108 | no adapter surface |
| crates/ui-egui | 1375 | 0 | 0 | 1375 | wordcraft's egui front end; this project's UI is Emacs |
| crates/layout | 1081 | 0 | 0 | 1081 | line breaking, bidi, shaping, pagination: reached only through page images and page counts |
| crates/validate | 803 | 0 | 0 | 803 | OOXML validator; only its 30 calibration packages are used (as fixtures, see below) |
| crates/docx | 487 | 0 | 0 | 487 | applicable, not ported: each case builds a WordprocessingML package in code (backlog) |
| crates/doc | 386 | 0 | 0 | 386 | document model operations, reached through the commands |
| crates/formats, crates/docbin | 85 | 0 | 0 | 85 | applicable, not ported: RTF, HTML, text and binary .doc readers (the open-by-content ports cover their entry) |
| crates/fonts, pdf, render, geom, control-key, zotero, mcp | 549 | 0 | 0 | 549 | font loading, PDF export, rasteriser, geometry, MCP server, citations: not reached by the adapter |
| apps/wordcraft, wordcraft-cli, wordcraft-web | 186 | 0 | 0 | 186 | application, command-line and web layers |

## wordcraft: ported and partial cases

| Upstream file | Upstream test | Status | Our test(s) | Note |
|---|---|---|---|---|
| `engine/src/tests.rs` | `doc_extension_dispatches_to_docbin` | ported | word-dyn/tests/upstream_open.rs a_garbage_doc_or_dot_file_is_an_error_not_a_blank_document; test/office-reader-word-upstream-test.el orwu-unrecognised-content-is-refused-by-name |  |
| `engine/src/tests.rs` | `encrypted_doc_asks_for_a_password_and_rejects_a_wrong_one` | partial | word-dyn/tests/upstream_open.rs an_encrypted_docx_asks_for_a_password_instead_of_opening_blank | the asking half; WordDoc::open takes no password, so the wrong-password and success halves have no adapter surface |
| `engine/src/tests.rs` | `aes_encrypted_packages_open_under_any_word_extension` | partial | word-dyn/tests/upstream_open.rs an_encrypted_docx_asks_for_a_password_instead_of_opening_blank | as above |
| `engine/src/tests.rs` | `txt_open_decodes_windows_1252_and_unmarked_utf16` | ported | word-dyn/tests/upstream_open.rs plain_text_is_decoded_as_windows_1252_or_unmarked_utf16 |  |
| `engine/src/tests.rs` | `documents_open_by_content_when_the_extension_is_wrong` | ported | word-dyn/tests/upstream_open.rs an_rtf_saved_under_a_word_name_opens_by_its_content, a_docx_package_under_a_doc_or_rtf_name_opens_by_its_content, bytes_that_are_no_document_under_a_word_name_are_an_error; test/office-reader-word-upstream-test.el orwu-documents-open-by-content-whatever-the-extension-says |  |
| `engine/src/tests.rs` | `word_xml_and_web_pages_saved_as_doc_open_by_content` | ported | word-dyn/tests/upstream_open.rs word_2003_xml_opens_under_every_word_extension, web_pages_saved_as_a_word_file_open_by_their_content, unrecognised_xml_under_a_word_name_is_an_error |  |
| `engine/src/tests.rs` | `unknown_text_extensions_open_as_text` | ported | word-dyn/tests/upstream_open.rs unknown_text_extensions_open_as_text, binary_files_are_refused_naming_the_file, an_rtf_under_a_temporary_name_opens_as_rtf; test/office-reader-word-upstream-test.el orwu-plain-text-files-open-as-text-whatever-the-extension |  |
| `engine/src/tests.rs` | `an_empty_file_opens_as_a_blank_document_saved_back_to_it` | ported | word-dyn/tests/upstream_open.rs a_zero_byte_docx_opens_blank_and_saves_back_to_the_same_path; test/office-reader-word-upstream-test.el orwu-an-empty-file-opens-as-a-blank-document-saved-back-to-it | found the adapter bug fixed in rust/word-dyn/src/word.rs |
| `engine/src/tests.rs` | `typing_enter_undo` | ported | word-dyn/tests/upstream_edit.rs typing_enter_and_undo_walk_back_one_step_at_a_time; test/office-reader-word-upstream-test.el orwu-enter-splits-undo-steps-and-redo-restores | in Emacs each command is its own undo step, so the joined typing of the engine test splits |
| `engine/src/tests.rs` | `backspace_and_delete` | ported | word-dyn/tests/upstream_edit.rs backspace_and_delete_take_one_character_and_join_paragraphs; test/office-reader-word-upstream-test.el orwu-backspace-and-delete-edit-from-both-sides |  |
| `engine/src/tests.rs` | `a_command_that_changes_nothing_is_not_an_edit` | ported | word-dyn/tests/upstream_edit.rs a_command_that_changes_nothing_is_not_an_edit; test/office-reader-word-upstream-test.el orwu-a-command-that-changes-nothing-is-not-an-edit |  |
| `engine/src/tests.rs` | `undo_to_takes_several_steps_back_at_once` | ported | word-dyn/tests/upstream_edit.rs undo_to_takes_several_steps_back_at_once; test/office-reader-word-upstream-test.el orwu-undo-history-jumps-several-steps-at-once |  |
| `engine/src/tests.rs` | `bold_toggles_selection_and_caret_word` | ported | word-dyn/tests/upstream_edit.rs bold_toggles_the_selection_and_italic_the_word_at_the_caret; test/office-reader-word-upstream-test.el orwu-bold-toggles-a-selection-and-then-the-word-at-the-caret |  |
| `engine/src/tests.rs` | `page_setup_and_breaks` | ported | word-dyn/tests/upstream_edit.rs page_setup_orientation_size_margins_and_section_breaks; test/office-reader-word-upstream-test.el orwu-page-setup-orientation-size-margins-and-section-breaks |  |
| `engine/src/tests.rs` | `layout_size_takes_a_custom_size_and_clamps_it` | ported | word-dyn/tests/upstream_edit.rs a_custom_page_size_is_clamped_and_junk_sizes_are_refused; test/office-reader-word-upstream-test.el orwu-a-custom-page-size-is-clamped-and-junk-sizes-are-refused |  |
| `engine/src/tests.rs` | `layout_size_refuses_a_page_its_margins_dont_fit` | partial | test/office-reader-word-upstream-test.el orwu-a-custom-page-size-is-clamped-and-junk-sizes-are-refused | one refusal (20 pt wide with default margins) |
| `engine/src/tests/typing.rs` | `enter_twice_after_a_list_item_ends_the_list` | ported | word-dyn/tests/upstream_edit.rs a_list_item_gives_way_to_normal_text_on_a_second_enter; test/office-reader-word-upstream-test.el orwu-a-bullet-list-ends-on-the-second-enter |  |
| `engine/src/tests/typing.rs` | `shift_tab_and_tab_change_list_levels` | ported | word-dyn/tests/upstream_edit.rs tab_and_shift_tab_change_list_levels |  |
| `engine/src/tests/typing.rs` | `overtype_replaces_the_characters_after_the_caret` | ported | word-dyn/tests/upstream_edit.rs overtype_replaces_the_characters_after_the_caret |  |
| `engine/src/tests/typing.rs` | `backspace_and_delete_remove_a_section_break` | ported | word-dyn/tests/upstream_edit.rs backspace_and_delete_remove_a_section_break |  |
| `engine/src/tests/typing.rs` | `backspace_with_the_whole_table_selected_removes_the_table` | ported | word-dyn/tests/upstream_objects.rs deleting_the_selected_table_and_undoing_brings_it_back; test/office-reader-word-upstream-test.el orwu-backspace-with-the-table-selected-removes-it-and-undo-restores-it |  |
| `engine/src/tests/typing.rs` | `delete_with_the_whole_table_selected_clears_the_cells_and_keeps_the_table` | ported | word-dyn/tests/upstream_objects.rs deleting_with_the_table_selected_clears_the_cells_and_keeps_the_table |  |
| `engine/src/tests.rs` | `tables_commands` | ported | word-dyn/tests/upstream_objects.rs tab_in_the_last_cell_appends_a_row, a_table_filled_cell_by_cell_keeps_its_text_through_a_save; test/office-reader-word-upstream-test.el orwu-a-table-takes-cell-text-rows-and-columns-and-can-be-deleted |  |
| `engine/src/tests.rs` | `select_all_grows_cell_then_row_then_table_then_document` | ported | test/office-reader-word-upstream-test.el orwu-select-all-grows-from-cell-to-row-to-table-to-document |  |
| `engine/src/tests.rs` | `copy_whole_table_pastes_a_table` | ported | word-dyn/tests/upstream_objects.rs copying_a_table_and_pasting_it_makes_a_second_table |  |
| `engine/src/tests.rs` | `split_table_ends_and_restarts_a_merge_it_cuts` | partial | word-dyn/tests/upstream_objects.rs a_merged_cell_survives_a_save_and_a_split_table_keeps_both_parts | one split under a merge, saved and reopened; the per-cell vmerge states are engine-internal |
| `engine/src/tests.rs` | `track_changes_and_accept` | ported | test/office-reader-word-upstream-test.el orwu-tracked-changes-keep-deleted-text-until-accepted |  |
| `engine/src/tests.rs` | `reject_all_removes_a_tracked_paragraph_break` | ported | word-dyn/tests/upstream_objects.rs a_tracked_paragraph_break_can_be_rejected_and_a_tracked_edit_accepted |  |
| `engine/src/tests.rs` | `accept_all_keeps_a_tracked_paragraph_break` | partial | word-dyn/tests/upstream_objects.rs a_tracked_paragraph_break_can_be_rejected_and_a_tracked_edit_accepted | accept of a tracked insertion |
| `engine/src/tests.rs` | `comments` | ported | test/office-reader-word-upstream-test.el orwu-comments-are-created-edited-replied-to-and-deleted; word-dyn/tests/upstream_objects.rs tracked_changes_and_comments_survive_a_save_with_their_authors |  |
| `engine/src/tests.rs` | `toc_and_fields` | partial | test/office-reader-word-upstream-test.el orwu-a-table-of-contents-lists-headings-and-updates-once | the contents part |
| `engine/src/tests.rs` | `text_box_insert_puts_the_caret_inside` | ported | test/office-reader-word-upstream-test.el orwu-a-text-box-takes-the-caret-and-stays-out-of-the-body-text; word-dyn/tests/upstream_objects.rs a_text_box_keeps_its_text_through_a_save_and_stays_out_of_the_body_paragraphs |  |
| `engine/src/tests.rs` | `text_box_in_a_table_cell_shows_its_text` | partial | word-dyn/tests/upstream_objects.rs a_text_box_cannot_hold_another_text_box | the nested-box refusal |
| `engine/src/tests.rs` | `copying_an_equation_puts_mathml_on_the_clipboard` | ported | word-dyn/tests/upstream_objects.rs an_equation_copies_as_mathml_and_survives_a_save; test/office-reader-word-upstream-test.el orwu-an-equation-is-copied-as-mathml-and-pastes-back |  |
| `engine/src/tests.rs` | `word_count_includes_text_boxes_by_default` | ported | word-dyn/tests/upstream_objects.rs word_count_includes_text_boxes_unless_told_otherwise |  |
| `engine/src/tests.rs` | `change_case_sentence_ignores_decimal_points` | ported | word-dyn/tests/upstream_objects.rs change_case_covers_lower_upper_and_sentence_modes |  |
| `engine/src/tests.rs` | `header_and_footer_commands_change_the_section_of_the_header_the_caret_is_in` | partial | word-dyn/tests/upstream_objects.rs a_header_and_a_footer_are_saved_and_read_back; test/office-reader-word-upstream-test.el orwu-header-footer-notes-picture-and-text-box-survive-save-and-reopen | header and footer text only; the per-section link and position commands need engine internals |

### Derived scenarios (no single upstream case)

| Our test(s) | Scenario |
|---|---|
| word-dyn/tests/upstream_edit.rs a_paragraph_style_makes_a_heading_the_outline_lists; test/office-reader-word-upstream-test.el orwu-a-heading-style-reaches-the-outline-and-enter-leaves-it | a heading style reaches the outline and Enter leaves it |
| word-dyn/tests/upstream_edit.rs korean_text_splits_joins_and_survives_a_save; test/office-reader-word-upstream-test.el orwu-korean-typing-splits-joins-and-survives-a-save | Korean typing, join by backspace, save and reopen |
| word-dyn/tests/upstream_objects.rs a_footnote_and_an_endnote_are_saved_and_read_back; test/office-reader-word-upstream-test.el orwu-a-footnote-is-refused-outside-the-body-and-numbered-inside-it | footnote text survives a save; undo removes it |
| word-dyn/tests/upstream_objects.rs a_picture_inserted_from_a_file_is_saved_and_read_back | a picture from a file survives a save |
| word-dyn/tests/upstream_objects.rs a_date_field_stays_a_field_object_through_a_save | a field stays one inline object through a save |
| word-dyn/tests/upstream_objects.rs two_columns_flow_text_into_the_second_column_and_survive_a_save | two columns: the later text is in the second column after a save |
| test/office-reader-word-upstream-test.el orwu-structure-survives-save-and-reopen, orwu-korean-typing-splits-joins-and-survives-a-save, orwu-tracked-edits-and-comments-survive-save-and-reopen | headings, table, landscape page, tracked edits and comments through the visited buffer's save |
| word-dyn/tests/upstream_open.rs calibration_control_package_opens_with_its_text_and_comment, calibration_packages_that_cannot_be_read_are_refused_with_a_message, calibration_packages_with_one_structural_defect_open_with_the_controls_first_paragraph, calibration_drawing_packages_open_and_lay_out; test/office-reader-word-upstream-test.el orwu-damaged-packages-are-refused-and-sound-ones-open, orwu-packages-with-one-structural-defect-open-with-the-controls-first-paragraph | the 30 calibration packages of wordcraft's validator corpus: 2 are refused (not a zip, malformed main part), 28 open |

## rhwp by group

| Group | Cases | Ported | Partial | Not ported | Why the rest is not ported |
|---|---|---|---|---|---|
| src/wasm_api/tests.rs, src/document_core (commands, queries, converters, table_calc) | 790 | 17 | 4 | 769 | applicable through `HwpSession::execute`, `edit_command` and `save`; the rest is the backlog below |
| the same files: render, export and UI policy tests (by test name) | 11 | 0 | 0 | 11 | no adapter surface |
| src/parser/hwp3 | 66 | 0 | 0 | 66 | HWP 3.0 parser internals; the adapter scenarios open four real HWP 3.0 files and a password one |
| src/parser (other), src/serializer | 962 | 0 | 0 | 962 | reader and writer internals; observable through open and the save round trips |
| src/renderer, model, doclang, agent, emf, paint, diagnostics, docdiff and the rest | 2056 | 0 | 0 | 2056 | rendering pipeline, data model, DSL, AI agent and diagnostics internals |

## rhwp: ported and partial cases (`src/` tests and the GitHub `tests/` files)

| Upstream file | Upstream test | Status | Our test(s) | Note |
|---|---|---|---|---|
| `tests/hml_parser.rs` | `detects_utf16le_hwpml_29_by_root_signature` | ported | hwp-dyn/tests/upstream_hml.rs hml_opens_by_content_in_utf8_with_bom_and_in_both_utf16_orders; test/office-reader-hwp-upstream-test.el orhu-hml-opens-by-content-in-each-encoding |  |
| `tests/hml_parser.rs` | `detects_utf16be_hwpml_29_by_root_signature` | ported | as above |  |
| `tests/hml_parser.rs` | `detects_utf8_bom_hwpml_29_by_root_signature` | ported | as above |  |
| `tests/hml_parser.rs` | `does_not_detect_ordinary_xml_or_html_as_hml` | ported | hwp-dyn/tests/upstream_hml.rs ordinary_xml_and_html_are_not_taken_for_hml |  |
| `tests/hml_parser.rs` | `does_not_detect_hwpml_named_xml_without_a_version_signature` | ported | as above |  |
| `tests/hml_parser.rs` | `does_not_detect_malformed_utf8_as_hml` | ported | hwp-dyn/tests/upstream_hml.rs hml_with_malformed_utf8_is_refused |  |
| `tests/hml_parser.rs` | `accepts_doctype_with_safe_literal_entity` | ported | hwp-dyn/tests/upstream_hml.rs a_doctype_declaring_only_a_literal_entity_still_opens |  |
| `tests/hml_parser.rs` | `rejects_invalid_xml_character_references_in_doctype_entities` | ported | hwp-dyn/tests/upstream_hml.rs entities_standing_for_characters_xml_forbids_are_refused |  |
| `tests/hml_parser.rs` | `rejects_nested_entity_expansion` | ported | hwp-dyn/tests/upstream_hml.rs entities_that_expand_into_entities_or_read_files_are_refused; test/office-reader-hwp-upstream-test.el orhu-hml-with-dangerous-entities-is-refused |  |
| `tests/hml_parser.rs` | `rejects_external_entity_reference` | ported | as above |  |
| `tests/hml_parser.rs` | `rejects_malformed_hml_xml` | ported | hwp-dyn/tests/upstream_hml.rs malformed_hml_is_refused |  |
| `tests/hml_parser.rs` | `maps_minimal_hwpml_body_text_into_document_ir` | ported | hwp-dyn/tests/upstream_hml.rs a_minimal_hml_document_opens_with_its_text | the text, not the IR |
| `tests/hml_parser.rs` | `parse_document_dispatches_hml_into_document_ir` | ported | hwp-dyn/tests/upstream_hml.rs hml_opens_whatever_its_file_name_says |  |
| `tests/hml_parser.rs` | `rectangle_position_parses_negative_offsets_like_table_does` | ported | hwp-dyn/tests/upstream_hml.rs a_rectangle_positioned_left_of_and_above_its_anchor_opens | opens; the offsets are IR |
| `tests/hml_parser.rs` | `maps_real_hwpml_291_formatting_table_fixture_without_losing_inline_order` | partial | hwp-dyn/tests/upstream_open.rs an_hml_table_document_opens_with_its_table_text_and_saves_as_hwp | opens, keeps its text through a save |
| `tests/issue_3865_search_text_in_table_cells.rs` | `opting_in_finds_text_inside_table_cells_with_navigable_context` | partial | hwp-dyn/tests/upstream_hml.rs a_search_finds_words_in_the_body_and_in_table_cells; test/office-reader-hwp-upstream-test.el orhu-hml-with-a-table-and-a-text-box-is-searchable | the cell word is found; cellContext is not in the adapter's hits |
| `tests/issue_3865_search_text_in_table_cells.rs` | `total_match_count_tracks_the_include_cells_navigation_set` | partial | as above | the adapter always searches cells: 2 hits for the shared word |
| `tests/hwp3_password_fixture.rs` | `actual_hwp3_password_fixture_requires_the_password_and_preserves_structure` | partial | hwp-dyn/tests/upstream_open.rs a_password_document_asks_for_the_password_then_opens_with_it; test/office-reader-hwp-upstream-test.el orhu-password-documents-signal-until-the-password-is-given, orhu-the-viewer-asks-for-the-password-and-opens-the-document | asks, refuses a wrong password, opens with the right one: 24 pages and the title; the IR assertions are internal |
| `tests/hwpx_password_fixture.rs` | `actual_odf_hwpx_fixture_requires_the_password_and_matches_plain_counterpart` | partial | as above, plus orhu-the-viewer-gives-up-after-three-wrong-passwords | 24 pages; the shape comparison with the plain twin is internal |
| `tests/issue_1391_memo_field_roundtrip.rs` | `aift_memo_parameters_and_body_roundtrips` | partial | hwp-dyn/tests/upstream_edit.rs memos_and_bookmarks_survive_a_save_in_both_formats; test/office-reader-hwp-upstream-test.el orhu-memo-and-bookmark-survive-a-save-and-reopen | memo and bookmark listed after a save in HWP and HWPX |
| `src/wasm_api/tests.rs` | `test_create_empty_document_is_editable` | ported | hwp-dyn/tests/upstream_edit.rs a_blank_document_takes_korean_text_and_saves_to_both_formats |  |
| `src/wasm_api/tests.rs` | `test_insert_text_in_cell` | ported | hwp-dyn/tests/upstream_edit.rs typing_and_deleting_in_a_table_cell_changes_only_that_cell |  |
| `src/wasm_api/tests.rs` | `test_delete_text_in_cell` | ported | as above |  |
| `src/wasm_api/tests.rs` | `test_insert_and_delete_roundtrip_in_cell` | ported | as above (with undo) |  |
| `src/wasm_api/tests.rs` | `test_insert_table_row_below` | ported | hwp-dyn/tests/upstream_edit.rs table_rows_and_columns_are_inserted_and_deleted_and_survive_a_save |  |
| `src/wasm_api/tests.rs` | `test_insert_table_column_right` | ported | as above |  |
| `src/wasm_api/tests.rs` | `test_table_structure_edit_roundtrip` | ported | as above; HWP and HWPX |  |
| `src/wasm_api/tests.rs` | `test_real_hwp_table_insert_row_roundtrip` | partial | hwp-dyn/tests/upstream_edit.rs documents_with_structure_keep_their_text_and_pages_through_a_save_in_hwp_and_hwpx | text and page count of real tables |
| `src/wasm_api/tests.rs` | `test_merge_table_cells` | ported | hwp-dyn/tests/upstream_edit.rs merged_cells_survive_a_save_in_both_formats; test/office-reader-hwp-upstream-test.el orhu-table-cells-take-text-rows-and-merges-and-survive-a-save-as-hwp-and-hwpx |  |
| `src/wasm_api/tests.rs` | `test_merge_cells_roundtrip_real_hwp` | ported | as above |  |
| `src/wasm_api/tests.rs` | `test_split_table_cell` | partial | existing rust/hwp-dyn/tests/session.rs merge_without_a_block_is_refused_and_split_restores_cells | already covered before this port |
| `src/wasm_api/tests.rs` | `test_delete_table_control` | ported | hwp-dyn/tests/upstream_edit.rs a_whole_table_is_deleted_and_comes_back_with_undo |  |
| `src/wasm_api/tests.rs` | `split_table_divides_rows_and_inherits_attrs` | partial | hwp-dyn/tests/upstream_edit.rs a_table_splits_in_two_at_the_caret_row_and_not_at_the_first_row | two tables, every cell kept |
| `src/wasm_api/tests.rs` | `split_table_at_first_row_is_rejected` | ported | as above |  |
| `src/wasm_api/tests.rs` | `split_table_survives_hwp_save_reload` | ported | as above |  |
| `src/wasm_api/tests.rs` | `split_survives_hwpx_save_reload` | ported | as above |  |
| `src/wasm_api/tests.rs` | `split_survives_snapshot_undo_roundtrip` | ported | as above (undo) |  |
| `src/wasm_api/tests.rs` | `test_repeated_enter_on_empty_paragraph` | ported | hwp-dyn/tests/upstream_edit.rs enter_on_an_empty_paragraph_can_be_repeated_and_undone_one_at_a_time |  |
| `src/wasm_api/tests.rs` | `test_roundtrip_no_edit` | ported | hwp-dyn/tests/upstream_edit.rs saving_without_an_edit_leaves_the_session_unmodified_and_the_text_unchanged; hwp-dyn/tests/upstream_edit.rs documents_with_structure_keep_their_text_and_pages_through_a_save_in_hwp_and_hwpx |  |
| `src/wasm_api/tests.rs` | `test_simple_text_insert_and_save` | ported | hwp-dyn/tests/upstream_edit.rs a_blank_document_takes_korean_text_and_saves_to_both_formats |  |
| `src/wasm_api/tests.rs` | `test_task229_field_roundtrip` | partial | test/office-reader-hwp-upstream-test.el orhu-hwpx-document-with-a-click-here-field-saves-and-reopens | a click-here field document keeps its text and the typed addition |

### Derived scenarios (no single upstream case)

| Our test(s) | Scenario |
|---|---|
| hwp-dyn/tests/upstream_open.rs hwp_3_0_documents_open_with_their_pages_and_text, an_hwp_3_0_document_saved_as_hwp_5_and_hwpx_reopens_with_the_same_text; test/office-reader-hwp-upstream-test.el orhu-hwp3-documents-open-render-and-have-a-page-size, orhu-hwp3-document-opens-in-the-viewer-and-saves-as-hwp-5 | four HWP 3.0 documents from rhwp's fuzz corpus open, render, and survive a save as HWP 5.0 and HWPX |
| hwp-dyn/tests/upstream_open.rs a_file_too_small_to_be_hwp_is_refused_with_a_message, a_compound_file_header_followed_by_garbage_is_refused, an_unrecognised_file_is_refused_not_opened_blank, drm_protected_containers_are_refused_by_name, a_bare_hwp3_signature_has_no_document_in_it, hwpml_of_an_unknown_version_is_refused_naming_the_version, a_generic_xml_file_is_not_taken_for_hwpml, truncated_hwp_and_hwpx_files_are_refused_not_opened_partly; test/office-reader-hwp-upstream-test.el orhu-damaged-and-unknown-files-are-refused-with-a-message, orhu-a-damaged-file-is-reported-and-no-document-is-shown, orhu-truncated-documents-do-not-crash-the-module | damaged, unknown, DRM and truncated files: a clear error, no blank document, no crash (the truncated cases only assert no crash) |
| hwp-dyn/tests/upstream_open.rs the_same_equation_document_in_hml_hwp_and_hwpx_has_the_same_text, hwpx_reference_documents_open_with_the_text_their_names_promise, table_documents_keep_their_cell_text_and_their_table; test/office-reader-hwp-upstream-test.el orhu-equation-document-reads-the-same-in-hml-hwp-and-hwpx, orhu-structured-documents-open-render-and-search | one document in HML, HWP and HWPX reads the same; 14 structured documents (footnotes, endnotes, forms, calculated cells, text boxes, headers, click-here fields) open, render and are searchable |
| hwp-dyn/tests/upstream_edit.rs footnotes_and_endnotes_survive_a_save_in_both_formats, a_table_inside_a_cell_is_created_and_saved | notes and nested tables through a save |
| hwp-dyn/tests/upstream_edit.rs documents_with_structure_keep_their_text_and_pages_through_a_save_in_hwp_and_hwpx | 11 documents saved as HWP and as HWPX keep text and page count |

## rhwp GitHub `tests/` files read

| File | Tests |
|---|---|
| `tests/hml_parser.rs` | 39 |
| `tests/hwp3_password_fixture.rs` | 11 |
| `tests/hwpx_password_fixture.rs` | 4 |
| `tests/hwp3_slice_index_oob_no_panic.rs` | 2 |
| `tests/hwp5_roundtrip_baseline.rs` | 3 |
| `tests/issue_1050_footnote_serialize.rs` | 7 |
| `tests/issue_1391_memo_field_roundtrip.rs` | 2 |
| `tests/issue_1915_hwp3_pagedef.rs` | 1 |
| `tests/issue_1950_hwp3_tab_charoffset.rs` | 1 |
| `tests/issue_2151_hwp3_ghost_page.rs` | 2 |
| `tests/issue_3236_split_single_cell_table.rs` | 1 |
| `tests/issue_3865_search_text_in_table_cells.rs` | 5 |
| `tests/issue_4398_orphan_fieldend.rs` | 1 |
| `tests/issue_838_field_set_value.rs` | 6 |

The ones not ported: `hwp3_slice_index_oob_no_panic.rs`, `hwp5_roundtrip_baseline.rs`, `issue_1050_footnote_serialize.rs`, `issue_1915_hwp3_pagedef.rs`, `issue_1950_hwp3_tab_charoffset.rs`, `issue_2151_hwp3_ghost_page.rs`, `issue_3236_split_single_cell_table.rs`, `issue_4398_orphan_fieldend.rs`, `issue_838_field_set_value.rs` assert on rhwp's IR, page-definition numbers or CLI output, which the adapter does not expose; the real files they use (`hwp3-pagedef-1915.hwp`, `issue1892_hwp3_tab_roundtrip.hwp`, `hwp3-empty-cell.hwp`, `footnote-tbox-01.hwp`) are opened, rendered and saved in the scenarios above. The other `hml_parser.rs` tests (equation entities, warnings, tail script code, shapes, XML limits) assert on the parser's data model and warning codes and are not ported; `issue_3865` cases about the include-cells flag and text-box exclusion describe an option the adapter does not have (its search always includes cells and text boxes).

## Not ported but applicable (backlog)

- wordcraft `crates/docx/tests/it` (487): hand-built WordprocessingML packages (bidi runs, content controls, sections, tabs, text boxes, privacy, passthrough, strict drawings). Each needs a package builder in the test; open through `WordDoc::open` and assert text and objects.
- wordcraft `crates/engine` command tests (about 2106): lists and autocorrect (`typing.rs`), find and replace, styles, table properties and resize, equations, mail merge, protection, references and citations, page commands per section, copy and paste formats. They need engine param shapes, read from the upstream tests case by case.
- wordcraft `crates/formats` and `docbin`: RTF, HTML and binary .doc inputs, beyond the by-content open scenarios.
- rhwp `src/wasm_api/tests.rs` and `src/document_core`: clipboard and HTML paste, styles, table captions and numbering, field names and values, IME cell edits, shape and picture commands.
- Caret and hit-testing across multiple columns, nested tables and right-to-left text: upstream tests are in `ui-egui` and `layout` and assert engine geometry; the existing rust/word-dyn/tests/word_doc.rs covers columns and cells through the adapter's `caret_rect`, `hit` and `move_caret`.
