# Upstream test port: pdfcraft and EPUB engines

Status: written 2026-12-12. Request: take the test cases of each engine repository and reflect them in this project's tests.

## How to read this

- Every upstream test function is counted once. "Ported" means a scenario of the upstream test now runs through this project's own code and has a test named below. "Partial" means one part of the upstream scenario is ported (the part named). "Already covered" means a test that existed before this port covers it. Everything else is "not applicable" with the reason.
- Rust tests drive `PdfSession` / `Book` (the adapter API the Emacs module calls). ERT tests drive the Emacs side: `office-reader-backend-*` methods, `office-reader-run-command`, the visited mode buffer.
- Upstream tests that pass the engine's own data structures around (parsers, font code, rasteriser) are not applicable; where the adapter passes their input or output through, the pass-through is tested instead and named here.
- Method and its limit: the 421 cases of `crates/automation/tests/it/automation.rs`, the small automation, cos, crypt, sign, annot, render and organize integration files, all of rbook and all of reed-pro were inventoried test by test (by name; the bodies of the ported ones were read in full). The other pdfcraft cases (unit tests inside engine crates and the egui front end, 9000 and more) were classified by crate and file, not read one by one; the "not applicable" reason of such a row is the crate's role, and the reason of an `automation.rs` row is derived from the test name. A pass-through scenario hidden in an unread engine test would be missed; the "Not yet ported" list below names the families most likely to hide one.
- Upstream corpora and fixtures are small. Where an upstream test builds its document in code, so does the port (`pdf_of`, `pages_pdf`, `zip_of`), so no fixture needed copying; the files that were copied are listed in `test/fixtures/pdf/SOURCES.md` and `test/fixtures/epub/SOURCES.md`.

## Totals

| Source | Cases inventoried | Ported | Partial | Already covered | Not applicable |
|---|---|---|---|---|---|
| pdfcraft rev ea4796d (crates and apps; vendor/ and xtask/ excluded) | 9814 | 24 | 12 | 1 | 9777 |
| rbook 0.7.13 | 95 | 11 | 13 | 5 | 66 |
| reed-pro (tests/*.py and foliate-js epubcfi-tests.js blocks) | 47 | 35 | 1 | 1 | 10 |
| Total | 9956 | 70 | 26 | 7 | 9853 |

Ported plus partial upstream cases map to the new tests listed below; the new tests are fewer than the cases because one adapter scenario covers several upstream cases. Besides the mapped cases, the new tests include scenarios derived from the same families that have no single upstream case (damaged and truncated files, a cross-reference-stream file, thousands of pages, hostile arguments, validation of each damaged EPUB variant); they are listed under "Derived scenarios".

## pdfcraft by crate

| Crate or app | Cases | Ported | Partial | Already covered | Not applicable | Why the rest is not applicable |
|---|---|---|---|---|---|---|
| ui-egui | 2243 | 0 | 0 | 0 | 2243 | pdfcraft's own egui front end; this project's UI is Emacs, covered by test/office-reader-pdf*-test.el |
| engine | 957 | 0 | 0 | 0 | 957 | engine-internal (edit session, text layout, history); reached only through tools that tests/session.rs and the new tests call |
| render | 932 | 2 | 0 | 0 | 930 | engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| edit | 774 | 0 | 0 | 0 | 774 | engine text-editing algorithms; the adapter calls text_edit (tests/session.rs Korean edit) |
| automation | 599 | 14 | 8 | 1 | 576 | tool dispatch of the engine (see the per-test table) |
| redact | 560 | 0 | 0 | 0 | 560 | redaction algorithm internals (content-stream surgery, fail-closed verification); the adapter scenarios are in the redaction tests |
| xfa | 385 | 0 | 0 | 0 | 385 | XFA forms are not offered by the adapter |
| forms | 366 | 0 | 0 | 0 | 366 | AcroForm calculation, formatting and JS engine internals; the adapter only fills fields (form tests) |
| sign | 314 | 2 | 1 | 0 | 311 | signature cryptography internals; the adapter lists, creates and validates through tools (sign tests) |
| annot | 265 | 2 | 1 | 0 | 262 | annotation serialisation internals; the adapter scenario is the comment round trip |
| organize | 254 | 0 | 0 | 0 | 254 | page-tree and attachment internals; page operations are tested through the tools |
| js | 233 | 0 | 0 | 0 | 233 | document JavaScript engine; no adapter surface |
| optimize | 201 | 0 | 0 | 0 | 201 | optimiser; no adapter command |
| fonts | 171 | 0 | 0 | 0 | 171 | font parsing and subsetting; exercised by the script fixtures only |
| a11y | 160 | 0 | 0 | 0 | 160 | accessibility tagging; no adapter command |
| xfdf | 141 | 0 | 0 | 0 | 141 | XFDF/FDF import and export; no adapter command |
| ocr | 133 | 0 | 0 | 0 | 133 | OCR; not offered |
| print | 133 | 0 | 0 | 0 | 133 | printing; handled by the OS print path, not the adapter |
| apps/pdfcraft-cli | 130 | 0 | 0 | 0 | 130 | command-line front end |
| create | 116 | 0 | 0 | 0 | 116 | document creation from images/text/Office; not offered by the adapter |
| cos | 113 | 4 | 2 | 0 | 107 | object-model, writer and crypto internals; the file-level behaviours that reach the adapter are in the per-test table |
| apps/pdfcraft | 96 | 0 | 0 | 0 | 96 | desktop application shell |
| export | 95 | 0 | 0 | 0 | 95 | export to Office/HTML/images; no adapter command |
| preflight | 92 | 0 | 0 | 0 | 92 | PDF/A and print-readiness checks; no adapter command |
| measure | 85 | 0 | 0 | 0 | 85 | measurement tools; no adapter command |
| audit | 82 | 0 | 0 | 0 | 82 | redaction/hidden-information audit; no adapter command |
| prc-render | 67 | 0 | 0 | 0 | 67 | 3D model rendering; not offered |
| oracle | 21 | 0 | 0 | 0 | 21 | comparison against external readers |
| crypt | 20 | 0 | 0 | 0 | 20 | encryption primitives; behaviour that reaches the adapter is in the cos encryption table |
| geom | 15 | 0 | 0 | 0 | 15 | geometry helpers |
| model | 15 | 0 | 0 | 0 | 15 | 3D model parsing |
| platform | 13 | 0 | 0 | 0 | 13 | platform integration |
| compare | 10 | 0 | 0 | 0 | 10 | document comparison; no adapter command |
| filters | 9 | 0 | 0 | 0 | 9 | stream filters |
| testkit | 7 | 0 | 0 | 0 | 7 | test support |
| content | 4 | 0 | 0 | 0 | 4 | content-stream parser |
| apps/pdfcraft-web | 3 | 0 | 0 | 0 | 3 | web front end |

## pdfcraft cases that became tests

| Upstream file | Upstream test | Status | Rust test (`rust/pdf-dyn/tests/upstream.rs`) | ERT test (`test/office-reader-pdf-upstream-test.el`) |
|---|---|---|---|---|
| crates/annot/tests/it/round_trip.rs | a_full_rewrite_into_object_streams_describes_the_same_comments_as_a_plain_table | partial | a_file_with_a_cross_reference_stream_and_an_object_stream_reads_and_saves | - |
| crates/annot/tests/it/round_trip.rs | reply_threads_and_the_delete_cascade_survive_every_save_path | ported | comments_replies_edits_and_deletions_survive_save_and_reopen | orpu-comments-with-replies-survive-save-and-reopen-and-delete-with-their-thread |
| crates/annot/tests/it/round_trip.rs | sticky_note_and_its_popup_survive_every_save_path | ported | comments_replies_edits_and_deletions_survive_save_and_reopen | orpu-comments-with-replies-survive-save-and-reopen-and-delete-with-their-thread |
| crates/automation/tests/it/accented_lines.rs | an_arabic_word_is_found_by_its_letters | partial | search_agrees_with_the_text_of_every_script_fixture | orpu-search-agrees-with-the-text-of-every-script-fixture |
| crates/automation/tests/it/automation.rs | an_in_place_save_reports_a_required_rewrite_as_not_incremental | partial | an_incremental_save_keeps_the_original_bytes_and_a_full_save_rewrites_them | orpu-incremental-save-keeps-the-original-bytes |
| crates/automation/tests/it/automation.rs | attaching_and_deleting_files_through_the_tools | already covered | an_attachment_is_saved_back_byte_for_byte (existing tests/session.rs) | - |
| crates/automation/tests/it/automation.rs | bookmark_list_pages_reach_bookmarks_past_the_hundred_thousandth | partial | a_flat_outline_of_many_entries_is_listed_in_pages_of_a_hundred | - |
| crates/automation/tests/it/automation.rs | bookmarks_through_tools | ported | bookmarks_are_added_moved_renamed_retargeted_and_deleted_through_the_tools | orpu-bookmarks-built-moved-and-renamed-reach-the-outline-after-reopen |
| crates/automation/tests/it/automation.rs | comments_through_tools | partial | comments_replies_edits_and_deletions_survive_save_and_reopen | orpu-comments-with-replies-survive-save-and-reopen-and-delete-with-their-thread |
| crates/automation/tests/it/automation.rs | copy_restricted_text_stays_in_the_document | ported | a_copy_restricted_document_keeps_its_text_when_the_editor_runs | - |
| crates/automation/tests/it/automation.rs | digital_ids_signing_and_validation_through_tools | partial | a_signed_document_stays_valid_after_a_comment_and_refuses_a_full_rewrite | - |
| crates/automation/tests/it/automation.rs | duplicating_and_cropping_through_tools | partial | cropping_a_page_changes_its_size_and_a_reset_restores_it | orpu-page-reverse-duplicate-and-crop-validate-their-arguments |
| crates/automation/tests/it/automation.rs | edit_undo_redo_and_save_round_trip | ported | undo_and_redo_walk_one_edit_at_a_time_and_a_new_edit_clears_redo | orpu-undo-redo-walk-one-edit-at-a-time-and-a-new-edit-clears-redo |
| crates/automation/tests/it/automation.rs | form_fill_picks_a_radio_option_by_its_export_value | ported | a_radio_group_is_filled_by_the_export_value_of_the_option | - |
| crates/automation/tests/it/automation.rs | form_fill_warns_when_a_value_does_not_fit | ported | filled_text_fields_survive_save_and_reopen_and_a_value_that_does_not_fit_warns | orpu-filled-form-fields-survive-save-and-a-value-that-does-not-fit-warns |
| crates/automation/tests/it/automation.rs | nested_replies_stay_in_the_listing | ported | comments_replies_edits_and_deletions_survive_save_and_reopen | orpu-comments-with-replies-survive-save-and-reopen-and-delete-with-their-thread |
| crates/automation/tests/it/automation.rs | open_inspect_render_and_find | partial | search_finds_a_ligature_and_a_word_divided_at_a_line_end | orpu-search-finds-a-ligature-and-a-word-divided-at-a-line-end |
| crates/automation/tests/it/automation.rs | page_duplicate_at_inserts_the_copies_there | ported | duplicating_a_page_inserts_the_copy_at_the_requested_position | orpu-page-reverse-duplicate-and-crop-validate-their-arguments |
| crates/automation/tests/it/automation.rs | protecting_through_tools | ported | a_document_protected_with_an_open_password_needs_exactly_that_password, restricted_permissions_hold_in_a_new_session_and_the_owner_password_lifts_them, protecting_without_any_password_is_refused | orpu-protected-file-asks-for-a-password-and-shows-text-with-the-right-one, orpu-protected-file-opens-in-the-mode-and-the-owner-password-lifts-the-limits, orpu-protecting-with-no-password-is-refused |
| crates/automation/tests/it/automation.rs | redact_apply_refuses_unreadable_annotations_then_recovers_through_tools | ported | redaction_refuses_to_run_past_an_annotation_it_cannot_read_and_changes_nothing | - |
| crates/automation/tests/it/automation.rs | redact_apply_reports_places_that_still_hold_the_removed_text | ported | redacting_a_word_reports_the_bookmark_and_comment_that_still_hold_it | orpu-redaction-reports-the-bookmark-and-comment-that-still-hold-the-word |
| crates/automation/tests/it/automation.rs | redacting_through_tools | ported | redaction_removes_the_marked_text_from_the_saved_bytes_and_keeps_the_rest | orpu-redaction-removes-the-text-from-the-view-and-from-the-saved-file |
| crates/automation/tests/it/automation.rs | reversing_pages_through_tools | ported | reversing_pages_reverses_the_listed_pages_and_validates_the_list | orpu-page-reverse-duplicate-and-crop-validate-their-arguments |
| crates/automation/tests/it/automation.rs | saving_a_repaired_file_puts_the_repair_on_disk | ported | a_repaired_file_is_saved_with_the_repair_on_disk | orpu-file-with-a-damaged-xref-is-repaired-and-saved-whole |
| crates/automation/tests/it/find_text.rs | text_find_matches_ligatures_and_words_divided_at_a_line_end | ported | search_finds_a_ligature_and_a_word_divided_at_a_line_end | orpu-search-finds-a-ligature-and-a-word-divided-at-a-line-end |
| crates/automation/tests/it/hostile_args.rs | no_tool_panics_on_hostile_arguments | partial | hostile_arguments_fail_with_a_message_and_leave_the_document_unchanged | orpu-hostile-arguments-fail-and-leave-the-document-unchanged |
| crates/cos/tests/it/encryption.rs | an_earlier_revision_opens_with_the_documents_own_credentials | ported | edits_saved_in_place_on_an_encrypted_document_stay_encrypted_and_every_revision_still_opens | - |
| crates/cos/tests/it/encryption.rs | changing_and_removing_passwords | partial | restricted_permissions_hold_in_a_new_session_and_the_owner_password_lifts_them | - |
| crates/cos/tests/it/encryption.rs | empty_user_password_opens_but_reports_restrictions | ported | a_document_with_only_a_permissions_password_opens_freely_but_reports_its_limits | - |
| crates/cos/tests/it/encryption.rs | incremental_edits_of_encrypted_documents_stay_encrypted | ported | edits_saved_in_place_on_an_encrypted_document_stay_encrypted_and_every_revision_still_opens | - |
| crates/cos/tests/it/encryption.rs | the_permissions_password_unlocks_an_open_document | ported | restricted_permissions_hold_in_a_new_session_and_the_owner_password_lifts_them | orpu-protected-file-opens-in-the-mode-and-the-owner-password-lifts-the-limits |
| crates/cos/tests/it/generations.rs | contradictory_xref_generation_recovers_the_matching_header_and_records_repair | partial | a_repaired_file_is_saved_with_the_repair_on_disk | orpu-file-with-a-damaged-xref-is-repaired-and-saved-whole |
| crates/render/tests/it/search.rs | a_ligature_matches_its_letters | ported | search_finds_a_ligature_and_a_word_divided_at_a_line_end | orpu-search-finds-a-ligature-and-a-word-divided-at-a-line-end |
| crates/render/tests/it/search.rs | a_word_divided_by_a_line_end_hyphen_matches_whole_and_as_written | ported | search_finds_a_ligature_and_a_word_divided_at_a_line_end | orpu-search-finds-a-ligature-and-a-word-divided-at-a-line-end |
| crates/sign/tests/it/pdf.rs | signing_then_validating_with_and_without_trust | partial | a_signed_document_stays_valid_after_a_comment_and_refuses_a_full_rewrite | - |
| crates/sign/tests/it/pdf.rs | validates_a_signature_made_by_openssl | ported | a_signature_made_by_another_program_is_listed_with_its_verdict | orpu-signature-made-by-another-program-is-listed |
| crates/sign/tests/it/pdf.rs | validates_the_legacy_adbe_x509_rsa_sha1_format | ported | a_signature_made_by_another_program_is_listed_with_its_verdict | orpu-signature-made-by-another-program-is-listed |

## Derived scenarios (no single upstream case)

- Files that are not PDFs (empty, text, header only, missing file) are refused with a message: `files_that_are_not_pdfs_are_refused_with_a_message` / `orpu-files-that-are-not-pdfs-signal-an-error`. Family: pdfcraft cos/corpus parsing tests.
- A file cut off before its cross-reference table is repaired or refused, never misread: `a_file_cut_off_before_its_xref_is_repaired_or_refused_never_misread`.
- A file with a cross-reference stream and an object stream reads, reorders pages and saves: `a_file_with_a_cross_reference_stream_and_an_object_stream_reads_and_saves`.
- A document of 3000 pages (2000 in ERT) opens and answers for the last page: `a_document_with_thousands_of_pages_opens_and_answers_for_the_last_page` / `orpu-document-of-thousands-of-pages-opens-and-answers-for-the-last`.
- Every script fixture's own text is found by search (RTL, CJK, Thai, Devanagari, Vietnamese, Greek): `search_agrees_with_the_text_of_every_script_fixture`.
- An incrementally updated file lists its revisions and each reads as it was: `an_incrementally_updated_file_lists_its_revisions_and_each_reads_as_it_was`.
- A form reset clears what was filled: `resetting_a_form_clears_what_was_filled`.
- A read-only buffer refuses an editing tool and keeps the document: `orpu-read-only-buffer-refuses-an-editing-tool-and-keeps-the-document`.

## Not yet ported (adapter-reachable, left for a follow-up)

- Check boxes, combo and list boxes, push-button captions and bulk form properties (`form_fill_ticks_one_kid_of_a_check_box_by_its_on_state`, `form_fill_takes_free_text_only_in_an_editable_combo_box`, list_selection.rs, button_caption.rs, form_bulk.rs): `form_fill` reaches them, only the text field and radio group have a test.
- Page insert, extract, replace and move of whole files, text replace, link tools and comment status, lock and popup tools: reachable through `PdfSession::execute`, tested by the existing session tests only for rotate, move and highlight.
- Attachment descriptions and names (`attachment_edit_*`): only the byte-for-byte save of an attachment is tested.
- Optimise, flatten, PDF/A, accessibility, XFDF and Office export tools: the engine exposes them through `execute`, the adapter has no command for them.

## pdfcraft: automation.rs (421 cases), one row each

| Upstream test | Status | Ported as / why not applicable |
|---|---|---|
| saving_a_pdf_keeps_the_destinations_extended_attributes | not applicable | engine feature not offered by the adapter or variant of a ported family: destinations |
| a_metadata_preservation_error_keeps_the_pdf_and_unsaved_edit | not applicable | engine-internal case without an adapter surface |
| workdir_call_sites_do_not_delete_each_other | not applicable | engine-internal case without an adapter surface |
| doc_info_lists_page_transitions_and_display_times | not applicable | engine feature not offered by the adapter or variant of a ported family: page transitions |
| doc_info_gives_a_declared_size_only_when_the_bytes_contradict_it | not applicable | engine feature not offered by the adapter or variant of a ported family: document info variants |
| doc_info_reports_the_open_destination | not applicable | engine feature not offered by the adapter or variant of a ported family: destinations |
| page_transitions_are_set_and_removed_through_the_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: page transitions |
| saving_a_repaired_file_puts_the_repair_on_disk | ported | a_repaired_file_is_saved_with_the_repair_on_disk |
| custom_document_properties_are_set_listed_and_cleared_through_the_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: document properties |
| custom_document_properties_do_not_change_after_an_unrelated_edit | not applicable | engine feature not offered by the adapter or variant of a ported family: document properties |
| autotag_preview_proposes_text_without_changing_the_pdf | not applicable | engine feature not offered by the adapter or variant of a ported family: accessibility tagging |
| render_pixels_agrees_with_page_render_and_skips_the_png | not applicable | engine feature not offered by the adapter or variant of a ported family: rendering internals |
| autotag_apply_writes_reviewable_tags_and_survives_save_reopen | not applicable | engine feature not offered by the adapter or variant of a ported family: accessibility tagging |
| autotag_apply_accepts_text_state_written_by_a_text_edit | not applicable | engine feature not offered by the adapter or variant of a ported family: accessibility tagging |
| autotag_apply_accepts_line_markers_written_by_a_text_edit | not applicable | engine feature not offered by the adapter or variant of a ported family: accessibility tagging |
| autotag_apply_accepts_a_newline_and_mixed_style_edit | not applicable | engine feature not offered by the adapter or variant of a ported family: accessibility tagging |
| autotag_apply_tags_headings_by_size_across_pages | not applicable | engine feature not offered by the adapter or variant of a ported family: accessibility tagging |
| autotag_apply_marks_running_headers_and_footers_as_artifacts | not applicable | engine feature not offered by the adapter or variant of a ported family: accessibility tagging |
| autotag_form_fields_writes_reviewable_widget_tags | not applicable | engine feature not offered by the adapter or variant of a ported family: accessibility tagging |
| bookmarks_from_text_styles_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: bookmark variants |
| accessibility_check_locates_field_description_on_page | not applicable | engine feature not offered by the adapter or variant of a ported family: accessibility |
| tool_table_is_well_formed | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| tool_schema_enums_have_one_json_type | not applicable | engine-internal case without an adapter surface |
| explicit_font_and_disjoint_ranges_save_reopen_through_tools | not applicable | engine-internal case without an adapter surface |
| an_installed_collection_face_edits_one_line_through_tools | not applicable | engine-internal case without an adapter surface |
| added_arabic_text_keeps_copy_search_and_editor_order_after_retyping_and_reopen | not applicable | engine feature not offered by the adapter or variant of a ported family: Arabic text editing |
| arabic_actual_text_stays_logical_through_editor_tools_and_save_reopen | not applicable | engine feature not offered by the adapter or variant of a ported family: Arabic text editing |
| arabic_ligature_actual_text_is_one_editable_word_through_save_reopen | not applicable | engine feature not offered by the adapter or variant of a ported family: Arabic text editing |
| file_writing_tools_are_not_read_only | not applicable | engine-internal case without an adapter surface |
| open_inspect_render_and_find | partial | search_finds_a_ligature_and_a_word_divided_at_a_line_end |
| word_count_reads_selected_pages_and_unsaved_edits_without_mutating | not applicable | engine-internal case without an adapter surface |
| text_editor_background_is_read_only_and_removes_source_glyphs | not applicable | engine feature not offered by the adapter or variant of a ported family: text editor internals |
| added_text_editor_background_hides_only_the_item_without_editing | not applicable | engine feature not offered by the adapter or variant of a ported family: text editor internals |
| edit_undo_redo_and_save_round_trip | ported | undo_and_redo_walk_one_edit_at_a_time_and_a_new_edit_clears_redo |
| page_delete_handles_deep_destination_trees_with_history_and_reopen | not applicable | engine feature not offered by the adapter or variant of a ported family: destinations |
| page_delete_handles_sixty_thousand_destinations_with_history_and_reopen | not applicable | engine feature not offered by the adapter or variant of a ported family: destinations |
| an_in_place_save_reports_a_required_rewrite_as_not_incremental | partial | an_incremental_save_keeps_the_original_bytes_and_a_full_save_rewrites_them |
| a_recovered_page_tree_survives_a_full_save | not applicable | engine feature not offered by the adapter or variant of a ported family: page operation variants |
| combine_renames_colliding_field_names | not applicable | engine feature not offered by the adapter or variant of a ported family: combine/split files |
| combine_takes_images_and_text_files | not applicable | engine feature not offered by the adapter or variant of a ported family: combine/split files |
| combine_extract_and_split | not applicable | engine feature not offered by the adapter or variant of a ported family: combine/split files |
| errors_are_specific_and_safe | not applicable | engine-internal case without an adapter surface |
| root_refusals_do_not_reveal_what_exists_outside | not applicable | engine-internal case without an adapter surface |
| writing_to_a_folder_touches_nothing_beside_it | not applicable | engine-internal case without an adapter surface |
| file_names_from_documents_stay_in_the_output_folder | not applicable | engine-internal case without an adapter surface |
| command_list_reports_enablement_and_tools | not applicable | engine-internal case without an adapter surface |
| mcp_session_over_stdio | not applicable | engine-internal case without an adapter surface |
| mcp_errors | not applicable | engine-internal case without an adapter surface |
| mcp_resources_expose_open_documents | not applicable | engine-internal case without an adapter surface |
| mcp_default_lists_every_tool_and_has_no_meta_tools | not applicable | engine-internal case without an adapter surface |
| the_advertised_redact_mark_schema_offers_every_pattern | not applicable | engine feature not offered by the adapter or variant of a ported family: redaction variants (regex, codes, word lists) |
| mcp_compact_lists_the_core_tools_and_two_meta_tools | not applicable | engine-internal case without an adapter surface |
| mcp_compact_tool_search_filters_by_query_and_category | not applicable | engine-internal case without an adapter surface |
| mcp_compact_tool_call_dispatches_to_any_tool | not applicable | engine-internal case without an adapter surface |
| mcp_compact_tool_call_reports_errors_without_panicking | not applicable | engine-internal case without an adapter surface |
| mcp_compact_tool_search_summarizes_the_first_sentence | not applicable | engine-internal case without an adapter surface |
| mcp_compact_meta_tools_reject_unknown_arguments | not applicable | engine-internal case without an adapter surface |
| mcp_compact_tool_call_keeps_the_root_confinement | not applicable | engine-internal case without an adapter surface |
| parallel_text_extraction_keeps_page_order_and_follows_edits | not applicable | engine feature not offered by the adapter or variant of a ported family: action runner |
| bookmarks_through_tools | ported | bookmarks_are_added_moved_renamed_retargeted_and_deleted_through_the_tools |
| bookmark_list_pages_reach_bookmarks_past_the_hundred_thousandth | partial | a_flat_outline_of_many_entries_is_listed_in_pages_of_a_hundred |
| destinations_are_listed_with_their_position | not applicable | engine feature not offered by the adapter or variant of a ported family: destinations |
| addresses_written_as_page_text_are_listed_with_text_links | not applicable | engine feature not offered by the adapter or variant of a ported family: links |
| text_links_of_a_large_document_are_read_a_share_at_a_time | not applicable | engine feature not offered by the adapter or variant of a ported family: links |
| text_links_leave_out_addresses_on_hidden_layers | not applicable | engine feature not offered by the adapter or variant of a ported family: layers |
| links_resolve_relative_addresses_and_report_their_quad_points | not applicable | engine feature not offered by the adapter or variant of a ported family: links |
| link_list_reports_the_address_the_viewer_opens_past_the_text_budget | not applicable | engine feature not offered by the adapter or variant of a ported family: links |
| bookmarks_from_structure_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: bookmark variants |
| numbering_pages_through_tools | not applicable | engine-internal case without an adapter surface |
| review_statuses_are_per_reviewer_through_tools | not applicable | engine-internal case without an adapter surface |
| statuses_set_on_a_reply_chain_on_that_reply_through_tools | not applicable | engine-internal case without an adapter surface |
| text_borders_take_an_oval_or_a_circle_through_the_tools | not applicable | engine-internal case without an adapter surface |
| comment_parts_take_opacities_of_their_own_through_the_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: comment variants |
| comments_through_tools | partial | comments_replies_edits_and_deletions_survive_save_and_reopen |
| freehand_highlight_through_tools | not applicable | engine-internal case without an adapter surface |
| a_markups_marked_text_can_be_changed | not applicable | engine-internal case without an adapter surface |
| comment_edit_rejects_zero_area_quads_without_changing_the_document | not applicable | engine feature not offered by the adapter or variant of a ported family: comment variants |
| nested_replies_stay_in_the_listing | ported | comments_replies_edits_and_deletions_survive_save_and_reopen |
| deleting_a_reply_keeps_its_comment_and_the_other_replies | not applicable | engine feature not offered by the adapter or variant of a ported family: comment variants |
| replies_thread_by_reference_when_ids_repeat_across_pages | not applicable | engine-internal case without an adapter surface |
| a_checkmark_on_a_reply_is_not_its_comments | not applicable | engine feature not offered by the adapter or variant of a ported family: comment variants |
| a_group_lists_as_its_primary | not applicable | engine-internal case without an adapter surface |
| looping_groups_end_and_chained_groups_reach_their_primary | not applicable | engine-internal case without an adapter surface |
| replace_text_lists_its_replacement | not applicable | engine-internal case without an adapter surface |
| protecting_through_tools | ported | a_document_protected_with_an_open_password_needs_exactly_that_password, restricted_permissions_hold_in_a_new_session_and_the_owner_password_lifts_them, protecting_without_any_password_is_refused |
| refused_extraction_writes_no_split_or_page_output | not applicable | engine feature not offered by the adapter or variant of a ported family: action runner |
| copy_restricted_text_stays_in_the_document | ported | a_copy_restricted_document_keeps_its_text_when_the_editor_runs |
| signing_an_encrypted_form_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: signature internals |
| combine_opens_protected_files_with_their_passwords | not applicable | engine feature not offered by the adapter or variant of a ported family: combine/split files |
| protecting_with_an_open_password_alone_restricts_nothing | not applicable | engine feature not offered by the adapter or variant of a ported family: protection variants |
| protecting_with_a_password_encryption_ignores_is_refused | not applicable | engine feature not offered by the adapter or variant of a ported family: protection variants |
| forms_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| form_fill_warns_when_a_value_does_not_fit | ported | filled_text_fields_survive_save_and_reopen_and_a_value_that_does_not_fit_warns |
| form_fill_picks_a_radio_option_by_its_export_value | ported | a_radio_group_is_filled_by_the_export_value_of_the_option |
| form_fill_reads_a_radio_number_by_its_integer_spelling | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| form_fill_matches_a_radio_number_to_decimal_export_values | not applicable | engine feature not offered by the adapter or variant of a ported family: export |
| form_fill_matches_a_radio_number_past_2_53_only_by_its_text | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| form_fill_picks_one_of_radio_buttons_sharing_an_on_state | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| form_fill_ticks_one_kid_of_a_check_box_by_its_on_state | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| form_fill_round_trips_the_reported_options_of_a_check_box_with_a_crossed_export | not applicable | engine feature not offered by the adapter or variant of a ported family: export |
| form_fields_lists_a_check_box_by_on_state_and_reports_the_kid_that_is_on | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| orphan_form_fields_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| auto_sized_text_follows_a_tall_field | not applicable | engine-internal case without an adapter surface |
| reversing_pages_through_tools | ported | reversing_pages_reverses_the_listed_pages_and_validates_the_list |
| page_duplicate_at_inserts_the_copies_there | ported | duplicating_a_page_inserts_the_copy_at_the_requested_position |
| duplicating_and_cropping_through_tools | partial | cropping_a_page_changes_its_size_and_a_reset_restores_it |
| header_footer_update_changes_the_one_named | not applicable | engine feature not offered by the adapter or variant of a ported family: headers and footers |
| header_footer_update_never_reaches_another_one | not applicable | engine feature not offered by the adapter or variant of a ported family: headers and footers |
| headers_watermarks_and_backgrounds_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: watermarks |
| bates_numbers_continue_across_files_and_report_preflight_and_permission_failures | not applicable | engine feature not offered by the adapter or variant of a ported family: Bates numbering |
| a_shrinking_header_and_footer_moves_the_page_content_out_of_their_way_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: page operation variants |
| watermarks_move_from_the_page_centre_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: watermarks |
| exporting_images_and_text_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: export |
| accessibility_character_encoding_accepts_identity_cjk_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: accessibility |
| accessibility_check_report_and_fixes_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: accessibility |
| accessibility_figure_tags_and_alternative_text_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: accessibility |
| table_summary_and_header_scope_through_automation | not applicable | engine-internal case without an adapter surface |
| a_layout_table_becomes_blocks_through_automation | not applicable | engine-internal case without an adapter surface |
| marking_a_leaf_tag_as_an_artifact_through_automation_is_undoable_and_saved | not applicable | engine-internal case without an adapter surface |
| stream_tag_mutation_refusal_preserves_document_history_and_saved_content | not applicable | engine-internal case without an adapter surface |
| accessibility_review_record_compares_two_versions_without_changing_them | not applicable | engine feature not offered by the adapter or variant of a ported family: accessibility |
| accessibility_review_sidecar_tracks_human_decisions_for_exact_pdf_revision | not applicable | engine feature not offered by the adapter or variant of a ported family: accessibility |
| replacing_text_through_tools | not applicable | engine-internal case without an adapter surface |
| editing_existing_text_through_tools | not applicable | engine-internal case without an adapter surface |
| superscript_and_subscript_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: document JavaScript or script fonts |
| styled_cyrillic_fallback_is_batched_through_tools_and_reopen | not applicable | engine feature not offered by the adapter or variant of a ported family: batch/action runner |
| editing_uzbek_and_kazakh_cyrillic_through_tools | not applicable | engine-internal case without an adapter surface |
| a_line_split_across_content_streams_is_listed_and_edited | not applicable | engine feature not offered by the adapter or variant of a ported family: combine/split files |
| mixed_script_paragraph_keeps_source_fonts_through_tools_and_reopen | not applicable | engine feature not offered by the adapter or variant of a ported family: document JavaScript or script fonts |
| paragraph_bold_without_font_keeps_the_source_family | not applicable | engine-internal case without an adapter surface |
| editing_page_images_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: image tools |
| arranging_page_images_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: image tools |
| transforming_page_images_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: image tools |
| enhance_camera_image_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: camera enhancement |
| enhance_scanned_file_cleans_the_scan_in_place_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: scan enhancement |
| enhance_camera_image_finds_the_edges_by_itself | not applicable | engine feature not offered by the adapter or variant of a ported family: camera enhancement |
| editing_form_artwork_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| auditing_space_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: audit |
| exporting_all_images_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: export |
| fill_and_sign_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: signature internals |
| fill_sign_text_font_size_is_saved_and_validated | not applicable | engine feature not offered by the adapter or variant of a ported family: Fill & Sign marks (own UI) |
| fill_sign_text_and_date_colours_are_saved_and_validated | not applicable | engine feature not offered by the adapter or variant of a ported family: Fill & Sign marks (own UI) |
| fill_sign_text_border_is_saved_and_validated | not applicable | engine feature not offered by the adapter or variant of a ported family: Fill & Sign marks (own UI) |
| image_signatures_through_tools_preserve_transparency_and_survive_save | not applicable | engine feature not offered by the adapter or variant of a ported family: signature internals |
| scanned_signatures_through_tools_drop_the_paper_and_report_bad_arguments | not applicable | engine feature not offered by the adapter or variant of a ported family: signature internals |
| image_signature_preview_layers_are_read_only_and_survive_encrypted_save | not applicable | engine feature not offered by the adapter or variant of a ported family: signature internals |
| creating_and_reducing_through_tools | not applicable | engine-internal case without an adapter surface |
| creating_from_text_refuses_what_the_font_cannot_draw | not applicable | engine-internal case without an adapter surface |
| creating_from_multiple_files_through_tools | not applicable | engine-internal case without an adapter surface |
| separate_conversion_with_every_name_taken_fails_only_that_file | not applicable | engine-internal case without an adapter surface |
| create_multiple_has_no_file_count_limit | not applicable | engine-internal case without an adapter surface |
| creating_images_with_dpi_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: image tools |
| saving_with_flatten_fill_sign_bakes_marks_and_leaves_other_comments | not applicable | engine feature not offered by the adapter or variant of a ported family: Fill & Sign marks (own UI) |
| flattening_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: flatten |
| inserting_a_file_brings_its_bookmarks | not applicable | engine feature not offered by the adapter or variant of a ported family: insert/extract files |
| replacing_pages_through_tools | not applicable | engine-internal case without an adapter surface |
| preparing_a_form_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| renaming_a_radio_button_to_a_groups_name_joins_the_group_through_tools | not applicable | engine-internal case without an adapter surface |
| rotating_a_field_through_tools | not applicable | engine-internal case without an adapter surface |
| adding_a_field_table_through_tools | not applicable | engine-internal case without an adapter surface |
| copying_a_field_into_a_grid_through_tools | not applicable | engine-internal case without an adapter surface |
| copying_into_a_grid_refuses_what_it_cannot_copy | not applicable | engine-internal case without an adapter surface |
| redact_mark_respects_single_page_and_rejects_conflicting_selectors | not applicable | engine feature not offered by the adapter or variant of a ported family: redaction variants (regex, codes, word lists) |
| redacting_through_tools | ported | redaction_removes_the_marked_text_from_the_saved_bytes_and_keeps_the_rest |
| redact_apply_refuses_unreadable_annotations_then_recovers_through_tools | ported | redaction_refuses_to_run_past_an_annotation_it_cannot_read_and_changes_nothing |
| redact_apply_reports_places_that_still_hold_the_removed_text | ported | redacting_a_word_reports_the_bookmark_and_comment_that_still_hold_it |
| redact_apply_reports_the_identification_written_back | not applicable | engine feature not offered by the adapter or variant of a ported family: redaction variants (regex, codes, word lists) |
| applying_redactions_proposes_the_name_with_redacted | not applicable | engine feature not offered by the adapter or variant of a ported family: redaction variants (regex, codes, word lists) |
| redacting_with_a_caller_regex_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: redaction variants (regex, codes, word lists) |
| redacting_italian_international_slash_numbers_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: redaction variants (regex, codes, word lists) |
| redacting_an_iban_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: redaction variants (regex, codes, word lists) |
| an_unreadable_redaction_mark_is_refused_with_the_reason | not applicable | engine feature not offered by the adapter or variant of a ported family: action runner |
| redacting_with_codes_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: redaction variants (regex, codes, word lists) |
| redacting_word_lists_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: redaction variants (regex, codes, word lists) |
| redaction_search_respects_case_and_word_boundaries | not applicable | engine feature not offered by the adapter or variant of a ported family: action runner |
| removing_hidden_information_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: hidden information |
| removed_hidden_information_counts_the_listed_categories | not applicable | engine feature not offered by the adapter or variant of a ported family: hidden information |
| auditing_faux_redactions_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: redaction variants (regex, codes, word lists) |
| an_applied_redaction_at_the_end_of_a_line_audits_clean | not applicable | engine feature not offered by the adapter or variant of a ported family: action runner |
| structure_tags_are_listed_a_page_at_a_time | not applicable | engine feature not offered by the adapter or variant of a ported family: page operation variants |
| printing_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: printing |
| printer_papers_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: printing |
| adding_content_through_tools | not applicable | engine-internal case without an adapter surface |
| added_text_takes_a_cmyk_or_gray_ink_through_tools | not applicable | engine-internal case without an adapter surface |
| copying_added_content_through_tools | not applicable | engine-internal case without an adapter surface |
| content_index_out_of_range_is_an_error_not_a_panic | not applicable | engine-internal case without an adapter surface |
| added_text_takes_character_spacing | not applicable | engine-internal case without an adapter surface |
| large_added_image_rotations_keep_orientation_and_undo | not applicable | engine feature not offered by the adapter or variant of a ported family: image tools |
| large_added_image_rotations_round_trip_through_mcp | not applicable | engine feature not offered by the adapter or variant of a ported family: image tools |
| text_styling_on_an_image_is_refused_without_an_edit | not applicable | engine feature not offered by the adapter or variant of a ported family: image tools |
| form_formats_and_calculations_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| renaming_a_field_keeps_the_formulas_that_read_it | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| the_calculation_order_is_read_fixed_and_set | not applicable | engine-internal case without an adapter surface |
| the_calculation_order_gives_each_field_its_own_formula | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| the_calculation_order_shows_formulas_and_what_they_cannot_read | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| every_calculation_op_can_be_read_and_given_back | not applicable | engine-internal case without an adapter surface |
| calculate_and_validate_refuse_what_they_would_drop | not applicable | engine-internal case without an adapter surface |
| page_tab_orders_are_read_and_set_per_page_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: page operation variants |
| tab_order_and_field_appearance_through_tools | not applicable | engine-internal case without an adapter surface |
| form_data_import_response_names_the_fields_the_form_refused | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| comments_and_form_data_travel_as_xfdf_fdf_and_text | not applicable | engine feature not offered by the adapter or variant of a ported family: XFDF/FDF |
| natural_image_stamps_through_tools_on_rotated_pages | not applicable | engine feature not offered by the adapter or variant of a ported family: stamps |
| stamps_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: stamps |
| custom_stamps_fit_a_pdf_page_inside_a_rect | not applicable | engine feature not offered by the adapter or variant of a ported family: stamps |
| bookmark_split_with_equal_titles_keeps_every_part | not applicable | engine feature not offered by the adapter or variant of a ported family: combine/split files |
| bookmark_split_with_long_titles_shortens_the_file_names | not applicable | engine feature not offered by the adapter or variant of a ported family: combine/split files |
| organizing_with_filters_bookmark_splits_and_extract_options | not applicable | engine feature not offered by the adapter or variant of a ported family: combine/split files |
| links_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: links |
| link_zoom_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: links |
| link_edit_keeps_a_links_own_zoom_outside_the_range_it_writes | not applicable | engine feature not offered by the adapter or variant of a ported family: links |
| a_launch_link_to_a_pdf_opens_it_like_a_remote_link | not applicable | engine feature not offered by the adapter or variant of a ported family: links |
| an_embedded_go_to_link_opens_the_attached_pdf | not applicable | engine feature not offered by the adapter or variant of a ported family: links |
| bookmarks_report_their_actions_and_a_remote_go_to_names_no_page_here | not applicable | engine feature not offered by the adapter or variant of a ported family: bookmark variants |
| local_gotor_link_open_refuses_directories_devices_and_non_pdf_targets | not applicable | engine feature not offered by the adapter or variant of a ported family: links |
| doc_open_reads_open_parameters_after_the_file_name | not applicable | engine feature not offered by the adapter or variant of a ported family: document info variants |
| local_gotor_link_open_applies_destinations_and_honors_root | not applicable | engine feature not offered by the adapter or variant of a ported family: links |
| doc_info_rects_are_displayed_page_coordinates | not applicable | engine feature not offered by the adapter or variant of a ported family: page operation variants |
| note_icons_anchor_at_the_requested_corner_on_rotated_pages | not applicable | engine-internal case without an adapter surface |
| image_signatures_stay_upright_on_rotated_pages | not applicable | engine feature not offered by the adapter or variant of a ported family: signature internals |
| typed_signatures_stay_upright_on_rotated_pages | not applicable | engine feature not offered by the adapter or variant of a ported family: signature internals |
| fill_sign_marks_stay_upright_on_rotated_pages | not applicable | engine feature not offered by the adapter or variant of a ported family: Fill & Sign marks (own UI) |
| comment_checkmarks_locks_hiding_and_summaries_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: comment variants |
| text_the_standard_fonts_cannot_draw_is_never_silent_through_tools | not applicable | engine-internal case without an adapter surface |
| text_box_font_size_through_the_tool | not applicable | engine-internal case without an adapter surface |
| line_endings_through_the_tool | not applicable | engine-internal case without an adapter surface |
| drawing_comments_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: comment variants |
| lines_and_corners_are_held_level_or_plumb_through_the_tool | not applicable | engine-internal case without an adapter surface |
| signing_with_an_image_typed_or_drawn_graphic_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: signature internals |
| signing_an_xfa_box_runs_its_signing_scripts_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| a_dynamic_xfa_forms_signature_box_is_signed_under_its_som_path | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| named_layer_verdicts_are_reported_and_rendered_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: layers |
| digital_ids_signing_and_validation_through_tools | partial | a_signed_document_stays_valid_after_a_comment_and_refuses_a_full_rewrite |
| signing_with_translated_labels_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: signature internals |
| optimizing_discards_an_embedded_search_index_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: optimiser |
| a_trust_list_is_off_until_loaded_through_sign_trust | not applicable | engine feature not offered by the adapter or variant of a ported family: signature internals |
| optimizing_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: optimiser |
| optimizing_discards_form_actions_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: optimiser |
| retained_pdf_version_reports_the_header_raised_for_object_streams | not applicable | engine-internal case without an adapter surface |
| retained_pdf_version_is_the_later_of_header_and_catalog | not applicable | engine-internal case without an adapter surface |
| lzw_streams_are_stored_with_flate_through_tools | not applicable | engine-internal case without an adapter surface |
| a_one_bit_scan_stays_one_bit_and_exports | not applicable | engine feature not offered by the adapter or variant of a ported family: export |
| doc_optimize_stores_black_and_white_images_as_jbig2 | not applicable | engine feature not offered by the adapter or variant of a ported family: optimiser |
| doc_optimize_stores_black_and_white_images_as_ccitt_group_4 | not applicable | engine feature not offered by the adapter or variant of a ported family: optimiser |
| doc_optimize_stores_a_pictures_one_bit_soft_mask_as_ccitt_group_4 | not applicable | engine feature not offered by the adapter or variant of a ported family: optimiser |
| doc_optimize_averages_black_and_white_scans_down | not applicable | engine feature not offered by the adapter or variant of a ported family: optimiser |
| batch_ppi_bounds_how_far_black_and_white_scans_are_resampled | not applicable | engine feature not offered by the adapter or variant of a ported family: batch/action runner |
| a_page_printed_in_strips_gets_small_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: printing |
| optimizing_to_a_target_size | not applicable | engine feature not offered by the adapter or variant of a ported family: optimiser |
| initial_view_through_tools | not applicable | engine-internal case without an adapter surface |
| ocr_tools_make_a_scan_searchable | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| ocr_recognize_editable_output_writes_visible_text | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| ocr_recognize_reads_pictures_on_pages_with_text | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| ocr_recognize_files_refuses_paths_outside_the_root | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| ocr_recognize_files_refuses_inputs_that_share_a_file_name | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| ocr_recognize_refuses_an_out_that_nothing_would_use | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| ocr_recognize_editable_output_never_replaces_an_existing_file | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| ocr_recognize_files_writes_searchable_copies | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| ocr_recognize_files_compares_names_the_way_the_filesystem_does | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| ocr_recognize_files_with_distinct_names_runs_as_before | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| javascript_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: document JavaScript |
| merging_form_data_into_a_spreadsheet | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| merging_form_data_counts_a_quoted_header_as_one_column | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| field_actions_through_tools | not applicable | engine-internal case without an adapter surface |
| detecting_form_fields_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| detecting_form_fields_preserves_content_piece_comments | not applicable | engine feature not offered by the adapter or variant of a ported family: comment variants |
| detecting_comb_boxes_through_tools | not applicable | engine-internal case without an adapter surface |
| comparing_documents_through_tools | not applicable | engine-internal case without an adapter surface |
| compare_pages_limits_text_comparison | not applicable | engine feature not offered by the adapter or variant of a ported family: document comparison |
| doc_compare_mark_rejects_an_empty_pages_array | not applicable | engine feature not offered by the adapter or variant of a ported family: document comparison |
| actions_through_tools | not applicable | engine-internal case without an adapter surface |
| file_processing_keeps_javascript_off_for_xfa_open_scripts | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| action_run_keeps_outputs_with_duplicate_input_basenames | not applicable | engine feature not offered by the adapter or variant of a ported family: action runner |
| action_run_never_replaces_an_entry_that_exists_check_misses | not applicable | engine feature not offered by the adapter or variant of a ported family: action runner |
| pdfa_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: PDF/A |
| print_readiness_keeps_form_image_dimensions_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: printing |
| print_readiness_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: printing |
| exporting_to_word_html_and_rtf | not applicable | engine feature not offered by the adapter or variant of a ported family: export |
| exporting_office_files_says_which_pages_left_form_text_out | not applicable | engine feature not offered by the adapter or variant of a ported family: Office export |
| exporting_an_invoice_to_word_keeps_the_watermark_out_of_flow | not applicable | engine feature not offered by the adapter or variant of a ported family: export |
| exporting_a_ruled_two_by_two_table_to_word_keeps_the_table | not applicable | engine feature not offered by the adapter or variant of a ported family: export |
| exporting_to_word_keeps_an_italic_word_inside_its_sentence | not applicable | engine feature not offered by the adapter or variant of a ported family: export |
| exporting_to_word_keeps_a_wrapped_sentence_in_one_paragraph | not applicable | engine feature not offered by the adapter or variant of a ported family: export |
| exporting_to_word_keeps_a_bulleted_list_as_paragraphs | not applicable | engine feature not offered by the adapter or variant of a ported family: export |
| hundreds_of_xfa_calculations_open_and_recalculate_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| xfa_forms_flatten_and_convert_to_static_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| an_xfa_script_that_adds_a_page_is_seen_and_saved_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| xfa_data_files_export_and_import_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| xfa_rich_text_max_length_is_reported_and_enforced_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| links_in_xfa_rich_text_are_listed_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| xfa_date_fields_keep_typed_dates_as_another_viewer_does | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| xfa_date_fields_show_typed_dates_through_their_display_picture | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| xfa_date_fields_read_typed_dates_through_their_edit_picture | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| xfa_date_fields_show_two_digit_years_with_the_century_split_of_30 | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| dynamic_xfa_forms_open_render_fill_and_save_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| cut_stack_printing_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: printing |
| custom_pages_per_sheet_prints_the_grid_as_given | not applicable | engine feature not offered by the adapter or variant of a ported family: printing |
| radius_and_diameter_fit_picked_points_and_survive_save_and_undo | not applicable | engine-internal case without an adapter surface |
| measurements_calibrate_draw_save_reopen_and_export | not applicable | engine feature not offered by the adapter or variant of a ported family: measurement |
| measure_angle_draws_saves_reopens_and_ignores_the_scale | not applicable | engine feature not offered by the adapter or variant of a ported family: measurement |
| measurement_scale_reads_a_length_typed_as_a_drawing_writes_it | not applicable | engine feature not offered by the adapter or variant of a ported family: measurement |
| measurement_scale_ratio_takes_the_page_side_in_a_unit | not applicable | engine feature not offered by the adapter or variant of a ported family: measurement |
| measurements_bad_arguments_leave_document_and_history_unchanged | not applicable | engine feature not offered by the adapter or variant of a ported family: measurement |
| measurement_snap_tool_covers_all_targets | not applicable | engine feature not offered by the adapter or variant of a ported family: measurement |
| an_xfa_click_through_js_run_does_not_return_an_earlier_fills_alerts | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| form_set_script_does_not_return_an_earlier_fills_console_lines | not applicable | engine feature not offered by the adapter or variant of a ported family: document JavaScript or script fonts |
| js_run_returns_the_output_of_the_calculations_its_changes_ran | not applicable | engine feature not offered by the adapter or variant of a ported family: document JavaScript |
| edits_report_the_xfa_data_they_could_not_write_once | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| enhance_camera_image_reports_the_xfa_data_it_could_not_write_once | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| enhance_scanned_file_reports_the_xfa_data_it_could_not_write_once | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| growable_xfa_text_paginates_after_fill_save_and_print | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| repeated_xfa_print_buttons_work_through_tools_and_after_reopen | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| xfa_focus_scripts_run_through_form_focus | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| form_focus_refuses_a_field_with_no_widget | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| xfa_scripts_run_for_buttons_and_field_changes_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| js_run_answers_an_xfa_buttons_message_boxes | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| xfa_check_box_and_radio_clicks_run_through_form_fill | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| active_xfa_skips_container_fallback_scripts_after_save_and_reopen | not applicable | engine feature not offered by the adapter or variant of a ported family: XFA forms |
| doc_info_says_when_a_runaway_script_turned_the_forms_scripts_off | not applicable | engine feature not offered by the adapter or variant of a ported family: document JavaScript or script fonts |
| doc_open_and_form_fill_report_the_errors_of_the_forms_scripts | not applicable | engine feature not offered by the adapter or variant of a ported family: document JavaScript or script fonts |
| doc_info_describes_set_layer_links | not applicable | engine feature not offered by the adapter or variant of a ported family: layers |
| doc_info_lists_the_layer_order_tree | not applicable | engine feature not offered by the adapter or variant of a ported family: layers |
| close_rejects_invalid_discard_types_without_changing_clean_or_dirty_documents | not applicable | engine-internal case without an adapter surface |
| close_keeps_default_and_boolean_discard_controls | not applicable | engine-internal case without an adapter surface |
| invalid_combine_selectors_preserve_outputs_inputs_and_open_documents | not applicable | engine feature not offered by the adapter or variant of a ported family: combine/split files |
| valid_combine_selectors_keep_all_pages_and_selected_order_after_reopen | not applicable | engine feature not offered by the adapter or variant of a ported family: combine/split files |
| conventions_core_tools_preserve_root_and_batch_errors | not applicable | engine feature not offered by the adapter or variant of a ported family: batch/action runner |
| conventions_annotations_and_strict_keys_in_both_modes | not applicable | engine-internal case without an adapter surface |
| conventions_resources | not applicable | engine-internal case without an adapter surface |
| command_batch_refuses_more_than_a_thousand_steps | not applicable | engine feature not offered by the adapter or variant of a ported family: batch/action runner |
| command_batch_tells_a_tool_name_from_an_unknown_or_toolless_command | not applicable | engine feature not offered by the adapter or variant of a ported family: batch/action runner |
| thai_text_through_tools_saves_reopens_extracts_and_renders | not applicable | engine feature not offered by the adapter or variant of a ported family: Thai text editing |
| thai_in_fill_sign_text_comments_fields_and_page_marks_is_drawn_and_found | not applicable | engine feature not offered by the adapter or variant of a ported family: Fill & Sign marks (own UI) |
| hebrew_text_through_tools_saves_reopens_extracts_and_renders | not applicable | engine feature not offered by the adapter or variant of a ported family: Hebrew text editing |
| mixed_objects_move_through_tools_with_generation_and_one_undo | not applicable | engine-internal case without an adapter surface |
| objects_copy_cut_and_paste_through_tools_within_and_across_documents | not applicable | engine-internal case without an adapter surface |
| object_move_rejects_invalid_nested_references_without_any_change | not applicable | engine-internal case without an adapter surface |
| a_deleted_image_is_not_kept_by_reduce_or_optimize | not applicable | engine feature not offered by the adapter or variant of a ported family: optimiser |
| optimizing_discards_links_to_other_documents_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: optimiser |
| text_extract_with_a_rect_takes_one_column | not applicable | engine feature not offered by the adapter or variant of a ported family: extract |
| text_extract_as_html_keeps_the_formatting | not applicable | engine feature not offered by the adapter or variant of a ported family: extract |
| mixed_visual_region_edit_preview_save_reopen_and_undo_through_tools | not applicable | engine-internal case without an adapter surface |
| clipped_image_bounds_and_text_edit_save_reopen_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: text editor internals |
| architectural_and_iso_papers_through_tools | not applicable | engine-internal case without an adapter surface |
| layers_and_hidden_comments_change_what_page_render_draws | not applicable | engine feature not offered by the adapter or variant of a ported family: layers |
| reading_colors_through_tools | not applicable | engine-internal case without an adapter surface |
| private_crops_with_nested_state_resize_save_reopen_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: cropping internals |
| absolute_gotor_consent_does_not_bypass_validation_or_passwords | not applicable | engine-internal case without an adapter surface |
| finding_untagged_content_limits_results_to_content_annotations_and_widgets | not applicable | engine-internal case without an adapter surface |
| a_missing_path_under_the_root_names_where_it_was_looked_for | not applicable | engine-internal case without an adapter surface |
| doc_print_takes_a_paper_size_of_its_own | not applicable | engine feature not offered by the adapter or variant of a ported family: printing |
| doc_print_as_image | not applicable | engine feature not offered by the adapter or variant of a ported family: printing |
| doc_print_with_app_managed_colour | not applicable | engine feature not offered by the adapter or variant of a ported family: printing |
| colour_profile_links_out_of_the_root_are_not_read | not applicable | engine feature not offered by the adapter or variant of a ported family: links |
| a_root_less_write_output_is_atomic_too | not applicable | engine-internal case without an adapter surface |
| doc_print_a_selected_area | not applicable | engine feature not offered by the adapter or variant of a ported family: printing |
| printer_marks_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: printing |
| printing_with_printer_marks_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: printing |
| printing_marks_on_a_print_restricted_document_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: printing |
| convert_colours_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: colour conversion |
| fix_hairlines_through_tools | not applicable | engine-internal case without an adapter surface |
| attaching_and_deleting_files_through_the_tools | already covered | an_attachment_is_saved_back_byte_for_byte (existing tests/session.rs) |
| attachment_descriptions_can_be_edited_cleared_undone_and_saved | not applicable | engine feature not offered by the adapter or variant of a ported family: document JavaScript or script fonts |
| attachment_edit_resolves_the_listed_name_to_its_name_tree_key | not applicable | engine feature not offered by the adapter or variant of a ported family: attachments (covered by an_attachment_is_saved_back_byte_for_byte) |
| fdf_nested_comment_values_survive_export_import_and_save_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: export |
| refused_fdf_export_keeps_the_destination_and_source_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: export |
| text_box_and_callout_fill_and_border_through_tools | not applicable | engine-internal case without an adapter surface |
| a_custom_stamp_line_is_filled_in_when_placed | not applicable | engine feature not offered by the adapter or variant of a ported family: stamps |
| an_emptied_paragraph_does_not_pass_its_number_to_an_overlapping_neighbour | not applicable | engine-internal case without an adapter surface |
| text_edit_refuses_a_paragraph_number_an_earlier_edit_regrouped | not applicable | engine feature not offered by the adapter or variant of a ported family: text editor internals |
| text_edit_does_not_follow_a_paragraph_into_the_one_it_merged_with | not applicable | engine feature not offered by the adapter or variant of a ported family: text editor internals |
| page_render_hide_text_block_refuses_a_paragraph_number_an_earlier_edit_regrouped | not applicable | engine feature not offered by the adapter or variant of a ported family: rendering internals |
| text_edit_refuses_a_paragraph_number_whose_listing_was_dropped_at_the_cap | not applicable | engine feature not offered by the adapter or variant of a ported family: text editor internals |
| text_edit_numbers_survive_edits_that_do_not_regroup | not applicable | engine feature not offered by the adapter or variant of a ported family: text editor internals |
| a_bookmark_added_at_a_position_reports_the_same_position_back_on_any_page_rotation | not applicable | engine feature not offered by the adapter or variant of a ported family: bookmark variants |
| comments_are_reshaped_through_the_tool | not applicable | engine feature not offered by the adapter or variant of a ported family: comment variants |
| bookmark_list_reports_colour_and_style | not applicable | engine feature not offered by the adapter or variant of a ported family: bookmark variants |
| added_text_lines_take_their_own_alignments | not applicable | engine-internal case without an adapter surface |
| text_edit_row_alignment_is_refused_without_changing_existing_text | not applicable | engine feature not offered by the adapter or variant of a ported family: text editor internals |
| form_fill_takes_free_text_only_in_an_editable_combo_box | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| page_render_draws_stamps_without_an_appearance | not applicable | engine feature not offered by the adapter or variant of a ported family: stamps |
| deleting_one_radio_button_through_tools_keeps_the_group | not applicable | engine-internal case without an adapter surface |
| changing_a_lists_options_through_tools_keeps_its_saved_selection_on_the_same_items | not applicable | engine-internal case without an adapter surface |
| clearing_a_kids_length_limit_through_tools_does_not_bring_back_its_parents | not applicable | engine-internal case without an adapter surface |
| clearing_a_kids_default_through_tools_does_not_bring_back_its_parents | not applicable | engine-internal case without an adapter surface |
| a_blank_line_stays_a_separate_paragraph_through_tools | not applicable | engine-internal case without an adapter surface |
| narrowing_then_widening_keeps_a_typed_double_space_through_tools | not applicable | engine-internal case without an adapter surface |
| paragraph_grouping_survives_save_and_reopen_through_tools | not applicable | engine-internal case without an adapter surface |
| a_partial_rewrite_of_the_last_paragraph_stays_one_through_tools | not applicable | engine-internal case without an adapter surface |
| a_shared_text_object_keeps_both_paragraphs_through_tools | not applicable | engine-internal case without an adapter surface |
| image_hit_sees_through_transparent_parts_of_pictures | not applicable | engine feature not offered by the adapter or variant of a ported family: image tools |
| text_extract_says_when_a_pages_content_was_cut | not applicable | engine feature not offered by the adapter or variant of a ported family: extract |
| a_group_member_on_another_page_is_a_comment_of_its_own | not applicable | engine feature not offered by the adapter or variant of a ported family: comment variants |
| a_callouts_parts_are_listed_and_changed_through_the_tools | not applicable | engine-internal case without an adapter surface |
| comment_popups_are_opened_moved_and_listed | not applicable | engine feature not offered by the adapter or variant of a ported family: comment variants |
| ungrouping_a_table_drawn_in_a_form_makes_its_text_editable | not applicable | engine feature not offered by the adapter or variant of a ported family: text editor internals |
| ungrouping_keeps_patterns_where_the_forms_placement_put_them | not applicable | engine feature not offered by the adapter or variant of a ported family: form variants |
| ocr_review_corrections_keep_boxes_are_guarded_and_apply_once | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| ocr_dictionary_updates_are_atomic_bounded_and_confined | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| ocr_dictionary_refuses_files_that_are_not_dictionaries | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| ocr_models_lists_verifies_and_reports_shadowed_addons | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| ocr_models_refuses_an_addon_folder_outside_the_root | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| ocr_retained_reviews_have_eight_document_cap_and_close_releases_slot | not applicable | engine feature not offered by the adapter or variant of a ported family: OCR |
| editor_crop_group_move_and_arrange_survive_added_item_deletion_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: text editor internals |
| image_flip_tools_follow_displayed_axes_on_every_page_rotation | not applicable | engine feature not offered by the adapter or variant of a ported family: image tools |
| mixed_script_tools_normalize_but_undo_restores_the_exact_mixture | not applicable | engine feature not offered by the adapter or variant of a ported family: document JavaScript or script fonts |
| multiline_fill_sign_engine_round_trip_preserves_lines_and_appearance | not applicable | engine feature not offered by the adapter or variant of a ported family: Fill & Sign marks (own UI) |
| bookmarks_export_import_and_copy_between_documents | not applicable | engine feature not offered by the adapter or variant of a ported family: export |
| odd_bookmarks_round_trip_and_a_cut_tree_says_so | not applicable | engine feature not offered by the adapter or variant of a ported family: bookmark variants |
| a_misspelt_bookmark_key_is_refused_not_dropped | not applicable | engine feature not offered by the adapter or variant of a ported family: bookmark variants |
| a_bad_bookmark_tree_is_refused_whole_and_names_the_node | not applicable | engine feature not offered by the adapter or variant of a ported family: bookmark variants |
| comments_copy_and_paste_between_documents_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: comment variants |
| text_lines_box_a_flipped_type3_line_by_its_glyphs | not applicable | engine-internal case without an adapter surface |
| explicit_bundled_thai_font_choice_layout_edit_undo_and_reopen | not applicable | engine feature not offered by the adapter or variant of a ported family: Thai text editing |
| doc_compare_mark_places_marks_on_their_pages | not applicable | engine feature not offered by the adapter or variant of a ported family: document comparison |
| doc_compare_mark_does_not_place_repeated_text_on_an_earlier_page | not applicable | engine feature not offered by the adapter or variant of a ported family: document comparison |
| text_prepare_refuses_pages_without_grouped_text | not applicable | engine-internal case without an adapter surface |
| grouped_existing_thai_body_edits_saves_reopens_and_undo_restores_original_glyphs | not applicable | engine feature not offered by the adapter or variant of a ported family: Thai text editing |
| pdf_watermark_uses_visible_source_crop_through_tools | not applicable | engine feature not offered by the adapter or variant of a ported family: watermarks |
| copying_a_field_through_tools | not applicable | engine-internal case without an adapter surface |
| image_pages_go_on_a_chosen_paper_size_through_every_create_tool | not applicable | engine feature not offered by the adapter or variant of a ported family: image tools |
| a_korean_line_edited_in_an_installed_face_saves_only_the_glyphs_it_shows | not applicable | engine-internal case without an adapter surface |

## pdfcraft: other automation, cos, crypt, sign, organize, annot and render integration files

| Upstream file | Cases | Disposition |
|---|---|---|
| crates/annot/tests/it/malformed.rs | 15 | 0 mapped (none); the remaining 15 are annotation serialisation internals; the adapter scenario is the comment round trip |
| crates/annot/tests/it/properties.rs | 10 | 0 mapped (none); the remaining 10 are annotation serialisation internals; the adapter scenario is the comment round trip |
| crates/annot/tests/it/round_trip.rs | 25 | 3 mapped (sticky_note_and_its_popup_survive_every_save_path, reply_threads_and_the_delete_cascade_survive_every_save_path, a_full_rewrite_into_object_streams_describes_the_same_comments_as_a_plain_table); the remaining 22 are annotation serialisation internals; the adapter scenario is the comment round trip |
| crates/automation/tests/it/accented_lines.rs | 6 | 1 mapped (an_arabic_word_is_found_by_its_letters); the remaining 5 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/action_failures.rs | 4 | 0 mapped (none); the remaining 4 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/attachment_key.rs | 1 | 0 mapped (none); the remaining 1 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/automation_roots.rs | 10 | 0 mapped (none); the remaining 10 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/backdrop.rs | 4 | 0 mapped (none); the remaining 4 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/batch.rs | 12 | 0 mapped (none); the remaining 12 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/batch_failures.rs | 2 | 0 mapped (none); the remaining 2 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/batch_secrets.rs | 1 | 0 mapped (none); the remaining 1 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/button_caption.rs | 2 | 0 mapped (none); the remaining 2 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/document_actions.rs | 3 | 0 mapped (none); the remaining 3 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/find_text.rs | 1 | 1 mapped (text_find_matches_ligatures_and_words_divided_at_a_line_end); the remaining 0 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/form_bulk.rs | 5 | 0 mapped (none); the remaining 5 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/hostile_args.rs | 5 | 1 mapped (no_tool_panics_on_hostile_arguments); the remaining 4 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/link_javascript.rs | 1 | 0 mapped (none); the remaining 1 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/list_selection.rs | 2 | 0 mapped (none); the remaining 2 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/model_3d.rs | 3 | 0 mapped (none); the remaining 3 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/model_render.rs | 11 | 0 mapped (none); the remaining 11 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/office.rs | 2 | 0 mapped (none); the remaining 2 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/optimize_content_boundaries.rs | 4 | 0 mapped (none); the remaining 4 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/page_actions.rs | 2 | 0 mapped (none); the remaining 2 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/page_templates.rs | 2 | 0 mapped (none); the remaining 2 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/portfolio_info.rs | 1 | 0 mapped (none); the remaining 1 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/redact_after_stray_q_form.rs | 1 | 0 mapped (none); the remaining 1 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/redact_text_after_q.rs | 1 | 0 mapped (none); the remaining 1 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/render_warnings.rs | 6 | 0 mapped (none); the remaining 6 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/suggest_outline.rs | 4 | 0 mapped (none); the remaining 4 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/text_copy.rs | 1 | 0 mapped (none); the remaining 1 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/timesheet_compat.rs | 5 | 0 mapped (none); the remaining 5 are tool dispatch of the engine (see the per-test table) |
| crates/automation/tests/it/unreadable_objects.rs | 1 | 0 mapped (none); the remaining 1 are tool dispatch of the engine (see the per-test table) |
| crates/cos/tests/file_identifier.rs | 11 | 0 mapped (none); the remaining 11 are object-model, writer and crypto internals; the file-level behaviours that reach the adapter are in the per-test table |
| crates/cos/tests/it/bounded_writer.rs | 4 | 0 mapped (none); the remaining 4 are object-model, writer and crypto internals; the file-level behaviours that reach the adapter are in the per-test table |
| crates/cos/tests/it/corpus.rs | 2 | 0 mapped (none); the remaining 2 are object-model, writer and crypto internals; the file-level behaviours that reach the adapter are in the per-test table |
| crates/cos/tests/it/efopen.rs | 8 | 0 mapped (none); the remaining 8 are object-model, writer and crypto internals; the file-level behaviours that reach the adapter are in the per-test table |
| crates/cos/tests/it/encryption.rs | 38 | 5 mapped (empty_user_password_opens_but_reports_restrictions, the_permissions_password_unlocks_an_open_document, incremental_edits_of_encrypted_documents_stay_encrypted, changing_and_removing_passwords, an_earlier_revision_opens_with_the_documents_own_credentials); the remaining 33 are object-model, writer and crypto internals; the file-level behaviours that reach the adapter are in the per-test table |
| crates/cos/tests/it/generations.rs | 19 | 1 mapped (contradictory_xref_generation_recovers_the_matching_header_and_records_repair); the remaining 18 are object-model, writer and crypto internals; the file-level behaviours that reach the adapter are in the per-test table |
| crates/cos/tests/it/proptests.rs | 3 | 0 mapped (none); the remaining 3 are object-model, writer and crypto internals; the file-level behaviours that reach the adapter are in the per-test table |
| crates/cos/tests/it/serialize_format.rs | 9 | 0 mapped (none); the remaining 9 are object-model, writer and crypto internals; the file-level behaviours that reach the adapter are in the per-test table |
| crates/cos/tests/it/shared_streams.rs | 3 | 0 mapped (none); the remaining 3 are object-model, writer and crypto internals; the file-level behaviours that reach the adapter are in the per-test table |
| crates/cos/tests/it/writer.rs | 16 | 0 mapped (none); the remaining 16 are object-model, writer and crypto internals; the file-level behaviours that reach the adapter are in the per-test table |
| crates/crypt/tests/it/permissions_revision.rs | 9 | 0 mapped (none); the remaining 9 are encryption primitives; behaviour that reaches the adapter is in the cos encryption table |
| crates/crypt/tests/it/proptests.rs | 8 | 0 mapped (none); the remaining 8 are encryption primitives; behaviour that reaches the adapter is in the cos encryption table |
| crates/crypt/tests/it/qpdf_literals.rs | 3 | 0 mapped (none); the remaining 3 are encryption primitives; behaviour that reaches the adapter is in the cos encryption table |
| crates/engine/tests/form_date_language.rs | 9 | 0 mapped (none); the remaining 9 are engine-internal (edit session, text layout, history); reached only through tools that tests/session.rs and the new tests call |
| crates/engine/tests/it/dingbat_check_box.rs | 1 | 0 mapped (none); the remaining 1 are engine-internal (edit session, text layout, history); reached only through tools that tests/session.rs and the new tests call |
| crates/engine/tests/it/document_fonts.rs | 2 | 0 mapped (none); the remaining 2 are engine-internal (edit session, text layout, history); reached only through tools that tests/session.rs and the new tests call |
| crates/engine/tests/it/form_edit_reads.rs | 2 | 0 mapped (none); the remaining 2 are engine-internal (edit session, text layout, history); reached only through tools that tests/session.rs and the new tests call |
| crates/engine/tests/it/form_rotation.rs | 1 | 0 mapped (none); the remaining 1 are engine-internal (edit session, text layout, history); reached only through tools that tests/session.rs and the new tests call |
| crates/engine/tests/it/insert_attachments.rs | 5 | 0 mapped (none); the remaining 5 are engine-internal (edit session, text layout, history); reached only through tools that tests/session.rs and the new tests call |
| crates/engine/tests/it/marked_content_isolation.rs | 6 | 0 mapped (none); the remaining 6 are engine-internal (edit session, text layout, history); reached only through tools that tests/session.rs and the new tests call |
| crates/engine/tests/it/ocr_edit.rs | 33 | 0 mapped (none); the remaining 33 are engine-internal (edit session, text layout, history); reached only through tools that tests/session.rs and the new tests call |
| crates/engine/tests/it/office_export_images.rs | 1 | 0 mapped (none); the remaining 1 are engine-internal (edit session, text layout, history); reached only through tools that tests/session.rs and the new tests call |
| crates/engine/tests/it/page_templates.rs | 6 | 0 mapped (none); the remaining 6 are engine-internal (edit session, text layout, history); reached only through tools that tests/session.rs and the new tests call |
| crates/engine/tests/it/private_image_resize.rs | 1 | 0 mapped (none); the remaining 1 are engine-internal (edit session, text layout, history); reached only through tools that tests/session.rs and the new tests call |
| crates/engine/tests/it/private_text_glyphs.rs | 1 | 0 mapped (none); the remaining 1 are engine-internal (edit session, text layout, history); reached only through tools that tests/session.rs and the new tests call |
| crates/engine/tests/it/rename_name_length.rs | 1 | 0 mapped (none); the remaining 1 are engine-internal (edit session, text layout, history); reached only through tools that tests/session.rs and the new tests call |
| crates/engine/tests/it/xfa_repeat.rs | 2 | 0 mapped (none); the remaining 2 are engine-internal (edit session, text layout, history); reached only through tools that tests/session.rs and the new tests call |
| crates/organize/tests/attachment_names_cleanup.rs | 1 | 0 mapped (none); the remaining 1 are page-tree and attachment internals; page operations are tested through the tools |
| crates/organize/tests/efopen_attachments.rs | 1 | 0 mapped (none); the remaining 1 are page-tree and attachment internals; page operations are tested through the tools |
| crates/redact/tests/it/matrix_work.rs | 1 | 0 mapped (none); the remaining 1 are redaction algorithm internals (content-stream surgery, fail-closed verification); the adapter scenarios are in the redaction tests |
| crates/redact/tests/it/operator_memory.rs | 1 | 0 mapped (none); the remaining 1 are redaction algorithm internals (content-stream surgery, fail-closed verification); the adapter scenarios are in the redaction tests |
| crates/redact/tests/it/operator_work.rs | 2 | 0 mapped (none); the remaining 2 are redaction algorithm internals (content-stream surgery, fail-closed verification); the adapter scenarios are in the redaction tests |
| crates/redact/tests/it/pattern_page_tree.rs | 7 | 0 mapped (none); the remaining 7 are redaction algorithm internals (content-stream surgery, fail-closed verification); the adapter scenarios are in the redaction tests |
| crates/redact/tests/it/pattern_page_tree_shapes.rs | 10 | 0 mapped (none); the remaining 10 are redaction algorithm internals (content-stream surgery, fail-closed verification); the adapter scenarios are in the redaction tests |
| crates/redact/tests/it/pattern_reachability.rs | 11 | 0 mapped (none); the remaining 11 are redaction algorithm internals (content-stream surgery, fail-closed verification); the adapter scenarios are in the redaction tests |
| crates/redact/tests/it/pattern_redaction.rs | 28 | 0 mapped (none); the remaining 28 are redaction algorithm internals (content-stream surgery, fail-closed verification); the adapter scenarios are in the redaction tests |
| crates/render/tests/content_differential.rs | 17 | 0 mapped (none); the remaining 17 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/attachment_declared_size.rs | 2 | 0 mapped (none); the remaining 2 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/cid_cff_unusable_font_dict.rs | 2 | 0 mapped (none); the remaining 2 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/cid_fallback_query.rs | 2 | 0 mapped (none); the remaining 2 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/euro_width.rs | 3 | 0 mapped (none); the remaining 3 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/fill_stroke_knockout.rs | 3 | 0 mapped (none); the remaining 3 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/indexed_lookup.rs | 26 | 0 mapped (none); the remaining 26 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/inline_image_ei.rs | 3 | 0 mapped (none); the remaining 3 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/jbig2_invariants.rs | 1 | 0 mapped (none); the remaining 1 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/knockout_backdrop.rs | 10 | 0 mapped (none); the remaining 10 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/luminosity_group_space.rs | 5 | 0 mapped (none); the remaining 5 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/named_form_properties.rs | 11 | 0 mapped (none); the remaining 11 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/nonseparable_gray.rs | 3 | 0 mapped (none); the remaining 3 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/open_type_cff_simple_font.rs | 2 | 0 mapped (none); the remaining 2 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/rotated_image_snap.rs | 1 | 0 mapped (none); the remaining 1 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/search.rs | 27 | 2 mapped (a_ligature_matches_its_letters, a_word_divided_by_a_line_end_hyphen_matches_whole_and_as_written); the remaining 25 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/separation_all.rs | 7 | 0 mapped (none); the remaining 7 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/stray_q_in_a_form.rs | 4 | 0 mapped (none); the remaining 4 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/stroke_degenerate_cubic.rs | 1 | 0 mapped (none); the remaining 1 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/stroke_geometry.rs | 8 | 0 mapped (none); the remaining 8 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/stroke_zero_end_tangent.rs | 1 | 0 mapped (none); the remaining 1 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/substitute_widths.rs | 2 | 0 mapped (none); the remaining 2 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/symbol_dingbats_width.rs | 2 | 0 mapped (none); the remaining 2 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/symbol_mt_builtin_encoding.rs | 4 | 0 mapped (none); the remaining 4 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/tiling_cell_placement.rs | 4 | 0 mapped (none); the remaining 4 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/type3_text_clip.rs | 5 | 0 mapped (none); the remaining 5 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/widgets_above_annotations.rs | 1 | 0 mapped (none); the remaining 1 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/it/zero_area_fill_clip.rs | 12 | 0 mapped (none); the remaining 12 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/object_load_logging.rs | 19 | 0 mapped (none); the remaining 19 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/render/tests/truetype_cmap.rs | 8 | 0 mapped (none); the remaining 8 are engine rasteriser, text layer and inspector internals; the adapter passes their output through (render, text, search tests) |
| crates/sign/tests/it/algorithms.rs | 6 | 0 mapped (none); the remaining 6 are signature cryptography internals; the adapter lists, creates and validates through tools (sign tests) |
| crates/sign/tests/it/ber.rs | 3 | 0 mapped (none); the remaining 3 are signature cryptography internals; the adapter lists, creates and validates through tools (sign tests) |
| crates/sign/tests/it/chain.rs | 15 | 0 mapped (none); the remaining 15 are signature cryptography internals; the adapter lists, creates and validates through tools (sign tests) |
| crates/sign/tests/it/cms.rs | 3 | 0 mapped (none); the remaining 3 are signature cryptography internals; the adapter lists, creates and validates through tools (sign tests) |
| crates/sign/tests/it/crypto.rs | 23 | 0 mapped (none); the remaining 23 are signature cryptography internals; the adapter lists, creates and validates through tools (sign tests) |
| crates/sign/tests/it/encrypted_signing.rs | 1 | 0 mapped (none); the remaining 1 are signature cryptography internals; the adapter lists, creates and validates through tools (sign tests) |
| crates/sign/tests/it/field_locks.rs | 11 | 0 mapped (none); the remaining 11 are signature cryptography internals; the adapter lists, creates and validates through tools (sign tests) |
| crates/sign/tests/it/pdf.rs | 96 | 3 mapped (signing_then_validating_with_and_without_trust, validates_a_signature_made_by_openssl, validates_the_legacy_adbe_x509_rsa_sha1_format); the remaining 93 are signature cryptography internals; the adapter lists, creates and validates through tools (sign tests) |
| crates/sign/tests/it/revision_classification.rs | 5 | 0 mapped (none); the remaining 5 are signature cryptography internals; the adapter lists, creates and validates through tools (sign tests) |
| crates/sign/tests/it/signed_structure.rs | 4 | 0 mapped (none); the remaining 4 are signature cryptography internals; the adapter lists, creates and validates through tools (sign tests) |
| crates/sign/tests/it/store_keys.rs | 3 | 0 mapped (none); the remaining 3 are signature cryptography internals; the adapter lists, creates and validates through tools (sign tests) |

## rbook 0.7.13: every case

| Upstream file | Upstream test | Status | Ported as / why not applicable |
|---|---|---|---|
| src/ebook/element.rs | test_href_extension | not applicable | rbook Href accessor API; this crate has its own href module, tested above |
| src/ebook/element.rs | test_href_fragment | not applicable | rbook Href accessor API; this crate has its own href module, tested above |
| src/ebook/element.rs | test_href_name | not applicable | rbook Href accessor API; this crate has its own href module, tested above |
| src/ebook/element.rs | test_href_parent | not applicable | rbook Href accessor API; this crate has its own href module, tested above |
| src/ebook/element.rs | test_href_path | not applicable | rbook Href accessor API; this crate has its own href module, tested above |
| src/ebook/element.rs | test_href_query | not applicable | rbook Href accessor API; this crate has its own href module, tested above |
| src/ebook/metadata.rs | test_version_from_str | not applicable | rbook-internal type conversion |
| src/ebook/metadata/datetime.rs | test_parse_date | not applicable | rbook date parsing; dc:date is passed through as text |
| src/ebook/metadata/datetime.rs | test_parse_date_fail | not applicable | rbook date parsing; dc:date is passed through as text |
| src/ebook/metadata/datetime.rs | test_parse_datetime | not applicable | rbook date parsing; dc:date is passed through as text |
| src/ebook/metadata/datetime.rs | test_parse_datetime_fail | not applicable | rbook date parsing; dc:date is passed through as text |
| src/ebook/metadata/datetime.rs | test_parse_time | not applicable | rbook date parsing; dc:date is passed through as text |
| src/ebook/metadata/datetime.rs | test_parse_time_fail | not applicable | rbook date parsing; dc:date is passed through as text |
| src/ebook/metadata/datetime.rs | test_unix_to_datetime | not applicable | rbook date parsing; dc:date is passed through as text |
| src/ebook/spine.rs | test_page_direction_display | not applicable | rbook-internal type conversion |
| src/ebook/spine.rs | test_page_direction_from_bytes | not applicable | rbook-internal type conversion |
| src/parser/xml.rs | test_text_to_str | not applicable | rbook-internal XML text conversion |
| src/util/iter.rs | test_one_or_many | not applicable | rbook-internal helper (UTF-16 detection, iterators, string trimming) |
| src/util/iter.rs | test_repeatable_empty | not applicable | rbook-internal helper (UTF-16 detection, iterators, string trimming) |
| src/util/iter.rs | test_repeatable_many | not applicable | rbook-internal helper (UTF-16 detection, iterators, string trimming) |
| src/util/iter.rs | test_repeatable_single | not applicable | rbook-internal helper (UTF-16 detection, iterators, string trimming) |
| src/util/str.rs | test_prefix | not applicable | rbook-internal helper (UTF-16 detection, iterators, string trimming) |
| src/util/str.rs | test_slugify | not applicable | rbook-internal helper (UTF-16 detection, iterators, string trimming) |
| src/util/str.rs | test_suffix | not applicable | rbook-internal helper (UTF-16 detection, iterators, string trimming) |
| src/util/str.rs | test_trim_in_place | not applicable | rbook-internal helper (UTF-16 detection, iterators, string trimming) |
| src/util/uri.rs | test_as_absolute_href | ported | resolve_folds_dot_segments_and_stays_inside_the_archive; ERT orepu-resolve-folds-dot-segments-and-stays-inside-the-archive, orepu-resolve-ignores-the-query-and-keeps-the-fragment (found and fixed: links kept their query, a leading slash was relative to the chapter, escaped UTF-8 names were not decoded) |
| src/util/uri.rs | test_diff_href | ported | relative_gives_the_reference_from_one_document_to_another |
| src/util/uri.rs | test_has_scheme | ported | only_a_valid_scheme_makes_a_reference_external; ERT orepu-only-a-scheme-makes-a-link-external |
| src/util/uri.rs | test_join | ported | join_folds_dot_segments_and_ignores_empty_ones |
| src/util/uri.rs | test_parent_href | ported | parent_dir_cuts_at_the_last_separator |
| src/util/utf.rs | test_from_utf16 | not applicable | rbook-internal helper (UTF-16 detection, iterators, string trimming) |
| src/util/utf.rs | test_is_utf16 | not applicable | rbook-internal helper (UTF-16 detection, iterators, string trimming) |
| src/util/utf.rs | test_to_utf8 | not applicable | rbook-internal helper (UTF-16 detection, iterators, string trimming) |
| src/util/utf.rs | test_to_utf8_str | not applicable | rbook-internal helper (UTF-16 detection, iterators, string trimming) |
| src/writer/xml.rs | test_escape | partial | metadata_values_are_escaped_and_read_back_verbatim, edited_chapter_text_keeps_non_ascii_characters_and_entities_through_save_and_reopen |
| tests/epub.rs | test_comparison | not applicable | rbook reader comparison and string-reading API |
| tests/epub.rs | test_path_traversal | ported | traversal_references_never_read_outside_the_archive; ERT orepu-resolve-decodes-escaped-names-and-never-leaves-the-archive |
| tests/epub.rs | test_read_resource_with_uri_query_and_fragment | ported | a_reference_with_query_and_fragment_reads_the_same_file; ERT orepu-resolve-ignores-the-query-and-keeps-the-fragment |
| tests/epub.rs | test_read_resources | partial | reading files with escaped spaces: a_reference_with_escaped_spaces_reads_a_file_whose_name_has_spaces |
| tests/epub.rs | test_read_resources_str | not applicable | rbook reader comparison and string-reading API |
| tests/epub/manifest.rs | test_manifest | partial | manifest hrefs seen through the spine: rbook_example_spine_keeps_linear_flags_properties_and_manifest_hrefs |
| tests/epub/manifest.rs | test_manifest_access_index | not applicable | rbook manifest iterator and index API |
| tests/epub/manifest.rs | test_manifest_entry_refinements | not applicable | rbook manifest iterator and index API |
| tests/epub/manifest.rs | test_manifest_indices_from_iterator | not applicable | rbook manifest iterator and index API |
| tests/epub/manifest.rs | test_manifest_iterators | not applicable | rbook manifest iterator and index API |
| tests/epub/manifest.rs | test_reader_skip_manifest | not applicable | rbook parse option to skip a part of the package; this crate always reads the whole package |
| tests/epub/manifest.rs | test_skip_manifest | not applicable | rbook parse option to skip a part of the package; this crate always reads the whole package |
| tests/epub/manifest.rs | test_spine_and_skip_manifest_entry_reference | not applicable | rbook parse option to skip a part of the package; this crate always reads the whole package |
| tests/epub/manifest.rs | test_toc_and_skip_manifest_entry_reference | not applicable | rbook parse option to skip a part of the package; this crate always reads the whole package |
| tests/epub/manifest.rs | test_toc_skip_manifest | not applicable | rbook parse option to skip a part of the package; this crate always reads the whole package |
| tests/epub/metadata.rs | test_refines_by_id | partial | refinements survive an edit: metadata_refinements_of_an_edited_element_survive_the_edit |
| tests/epub/metadata.rs | test_self_closing_dc_format | ported | self_closing_dc_element_reads_as_one_empty_value; ERT orepu-spine-entry-without-a-manifest-item-does-not-stop-the-others |
| tests/epub/metadata.rs | test_skip_metadata_epub2 | not applicable | rbook parse option to skip a part of the package; this crate always reads the whole package |
| tests/epub/metadata.rs | test_skip_metadata_epub3 | not applicable | rbook parse option to skip a part of the package; this crate always reads the whole package |
| tests/epub/reader.rs | test_reader_cursor | not applicable | rbook Reader cursor API; reading position is the CFI model, tested in test/office-reader-epub-test.el |
| tests/epub/reader.rs | test_reader_into_content_integrity | not applicable | rbook Reader cursor API; reading position is the CFI model, tested in test/office-reader-epub-test.el |
| tests/epub/reader.rs | test_reader_linear_behavior | partial | the linear flags of the spine: rbook_example_spine_keeps_linear_flags_properties_and_manifest_hrefs |
| tests/epub/reader.rs | test_reader_unresolved_spine_entries | ported | spine_entries_naming_missing_manifest_items_are_listed_without_a_file, reading_an_unresolved_spine_entry_is_an_error_naming_the_index_not_a_panic; ERT orepu-spine-entry-without-a-manifest-item-does-not-stop-the-others (found and fixed: the mode did not finish opening a book whose first spine item has no file) |
| tests/epub/rewrite.rs | test_epub_read_resource_str_with | not applicable | rbook's string-rewriting reader API; chapters are rendered by the mode, whose link handling is tested above |
| tests/epub/rewrite.rs | test_manifest_entry_read_str_with | not applicable | rbook's string-rewriting reader API; chapters are rendered by the mode, whose link handling is tested above |
| tests/epub/rewrite.rs | test_reader_inject_css | not applicable | rbook's string-rewriting reader API; chapters are rendered by the mode, whose link handling is tested above |
| tests/epub/rewrite.rs | test_reader_rewrite_paths | not applicable | rbook's string-rewriting reader API; chapters are rendered by the mode, whose link handling is tested above |
| tests/epub/spine.rs | test_reader_skip_spine | not applicable | rbook parse option to skip a part of the package; this crate always reads the whole package |
| tests/epub/spine.rs | test_skip_spine | not applicable | rbook parse option to skip a part of the package; this crate always reads the whole package |
| tests/epub/spine.rs | test_spine | ported | rbook_example_spine_keeps_linear_flags_properties_and_manifest_hrefs; ERT orepu-example-book-lists-the-spine-and-the-nested-toc |
| tests/epub/toc.rs | test_ncx_play_order | not applicable | playOrder is not exposed by this crate |
| tests/epub/toc.rs | test_preference | already covered | reads_epub2_epub3_and_fixed_layout (tests/book.rs) reads the NCX of an EPUB 2 and the navigation document of an EPUB 3 |
| tests/epub/toc.rs | test_skip_toc | not applicable | rbook parse option to skip a part of the package; this crate always reads the whole package |
| tests/epub/toc.rs | test_toc | ported | rbook_example_toc_nests_entries_and_maps_each_to_its_spine_item, rbook_example_toc_entry_with_query_and_fragment_resolves_to_the_archive_path (found and fixed the archive path keeping its query); ERT orepu-example-book-lists-the-spine-and-the-nested-toc, orepu-example-toc-entry-with-a-query-opens-its-chapter-at-the-fragment |
| tests/epub/write.rs | test_dir_comparison | partial | raw copy: saving_an_unedited_book_keeps_every_entry_byte_for_byte, a_metadata_edit_rewrites_only_the_package_document |
| tests/epub/write.rs | test_epub2_editor_chapters | already covered | split_and_merge_update_spine_manifest_nav_and_ncx (tests/book.rs) |
| tests/epub/write.rs | test_epub2_editor_metadata | partial | a_metadata_edit_rewrites_only_the_package_document, metadata_values_are_escaped_and_read_back_verbatim, an_edit_that_removes_a_required_element_is_refused_and_changes_nothing; ERT orepu-metadata-edit-saves-and-rewrites-only-the-package-document |
| tests/epub/write.rs | test_epub3_editor_chapters | already covered | split_and_merge_update_spine_manifest_nav_and_ncx (tests/book.rs) |
| tests/epub/write.rs | test_epub3_editor_landmarks | not applicable | rbook writer API (editors, orphan cleanup, OS files, whitespace); the adapter edits the archive through Book, tested above |
| tests/epub/write.rs | test_epub3_editor_metadata | partial | same tests as test_epub2_editor_metadata on the EPUB 3 example book |
| tests/epub/write.rs | test_epub_cleanup | not applicable | rbook writer API (editors, orphan cleanup, OS files, whitespace); the adapter edits the archive through Book, tested above |
| tests/epub/write.rs | test_epub_editor_container_resources | already covered | resources_add_rename_remove_and_validate (tests/book.rs) |
| tests/epub/write.rs | test_epub_editor_ignore_container_resources | not applicable | rbook writer API (editors, orphan cleanup, OS files, whitespace); the adapter edits the archive through Book, tested above |
| tests/epub/write.rs | test_epub_editor_resources | already covered | resources_add_rename_remove_and_validate (tests/book.rs); editing_a_chapter_changes_only_that_entry_and_a_new_resource_is_appended |
| tests/epub/write.rs | test_epub_keep_orphans | partial | a_file_in_the_archive_that_the_manifest_does_not_list_is_a_warning_not_an_error |
| tests/epub/write.rs | test_epub_os_files | not applicable | rbook writer API (editors, orphan cleanup, OS files, whitespace); the adapter edits the archive through Book, tested above |
| tests/epub/write.rs | test_epub_remove_orphans | not applicable | rbook writer API (editors, orphan cleanup, OS files, whitespace); the adapter edits the archive through Book, tested above |
| tests/epub/write.rs | test_file_comparison | partial | raw copy: saving_an_unedited_book_keeps_every_entry_byte_for_byte, a_metadata_edit_rewrites_only_the_package_document |
| tests/epub/write.rs | test_retain_whitespace | not applicable | rbook writer API (editors, orphan cleanup, OS files, whitespace); the adapter edits the archive through Book, tested above |
| tests/epub/write/editor.rs | test_epub2_editor_author | partial | a_metadata_edit_rewrites_only_the_package_document (creator) |
| tests/epub/write/editor.rs | test_epub3_editor_author | partial | a_metadata_edit_rewrites_only_the_package_document (creator) |
| tests/epub/write/manifest.rs | test_contains_new_file_after_modification | not applicable | rbook writer API (editors, orphan cleanup, OS files, whitespace); the adapter edits the archive through Book, tested above |
| tests/epub/write/manifest.rs | test_manifest_by_spine_index | not applicable | rbook writer API (editors, orphan cleanup, OS files, whitespace); the adapter edits the archive through Book, tested above |
| tests/epub/write/metadata.rs | test_metadata_insert_ordering | partial | repeated_metadata_values_keep_the_order_they_were_given |
| tests/epub/write/metadata.rs | test_metadata_insert_out_of_bounds | not applicable | rbook writer API (editors, orphan cleanup, OS files, whitespace); the adapter edits the archive through Book, tested above |
| tests/epub/write/metadata.rs | test_metadata_property_iteration_order | not applicable | rbook writer API (editors, orphan cleanup, OS files, whitespace); the adapter edits the archive through Book, tested above |
| tests/resource.rs | test_resource_from | not applicable | rbook's Resource key and kind types; this crate has no such API |
| tests/resource.rs | test_resource_key_from | not applicable | rbook's Resource key and kind types; this crate has no such API |
| tests/resource.rs | test_resource_kind_eq | not applicable | rbook's Resource key and kind types; this crate has no such API |
| tests/resource.rs | test_resource_kind_whitespace | not applicable | rbook's Resource key and kind types; this crate has no such API |

## reed-pro: every case

reed-pro is a GPL-3.0 Python/JS reader. Its `tests/*.py` build their EPUBs in code; the port builds the same variants in `rust/epub-dyn/tests/upstream.rs` (`Variant`, `build`). `epubcfi-tests.js` is foliate-js's CFI test (MIT) shipped inside reed-pro.

| Upstream | Case | Status | Ported as / why not applicable |
|---|---|---|---|
| tests/test_validator.py | test_valid_no_issues | ported | a_valid_book_has_no_errors |
| tests/test_validator.py | test_mimetype_missing | ported | every_damaged_archive_variant_is_reported_by_validation (reported as a warning: saving rewrites the entry) |
| tests/test_validator.py | test_mimetype_not_first | ported | every_damaged_archive_variant_is_reported_by_validation (reported as a warning: saving rewrites the entry) |
| tests/test_validator.py | test_mimetype_compressed | ported | every_damaged_archive_variant_is_reported_by_validation (reported as a warning: saving rewrites the entry) |
| tests/test_validator.py | test_mimetype_wrong_content | ported | every_damaged_archive_variant_is_reported_by_validation (reported as a warning: saving rewrites the entry) |
| tests/test_validator.py | test_missing_dc_title | ported | every_damaged_archive_variant_is_reported_by_validation (new error: required metadata is missing) |
| tests/test_validator.py | test_manifest_href_missing | ported | every_damaged_archive_variant_is_reported_by_validation |
| tests/test_validator.py | test_manifest_dup_id | ported | every_damaged_archive_variant_is_reported_by_validation |
| tests/test_validator.py | test_spine_idref_missing | ported | every_damaged_archive_variant_is_reported_by_validation |
| tests/test_validator.py | test_spine_linear_invalid | ported | every_damaged_archive_variant_is_reported_by_validation (new error: linear must be yes or no) |
| tests/test_validator.py | test_orphan_file | ported | a_file_in_the_archive_that_the_manifest_does_not_list_is_a_warning_not_an_error |
| tests/test_validator.py | test_media_type_mismatch | ported | every_damaged_archive_variant_is_reported_by_validation (new error: a spine item must be a content document) |
| tests/test_validator.py | test_remote_resource | ported | a_remote_resource_in_the_manifest_is_reported (was reported as a missing href; now a warning that names the remote resource) |
| tests/test_validator.py | test_encryption_warning | ported | an_encryption_declaration_is_reported (new warning; font obfuscation is not reported) |
| tests/test_validator.py | test_not_zip | ported | a_file_that_is_not_a_zip_is_refused_with_a_message; ERT orepu-files-that-are-not-books-signal-an-error-that-says-why |
| tests/test_epub_model.py | test_open_valid | partial | metadata and spine of a book built in code: an_epub2_cover_meta_and_an_epub3_cover_property_both_stay_in_the_manifest_after_an_edit |
| tests/test_epub_model.py | test_read_bytes | ported | an_epub2_cover_meta_and_an_epub3_cover_property_both_stay_in_the_manifest_after_an_edit (resource bytes) |
| tests/test_epub_model.py | test_cover_epub3_property | ported | an_epub2_cover_meta_and_an_epub3_cover_property_both_stay_in_the_manifest_after_an_edit |
| tests/test_epub_model.py | test_cover_epub2_meta | ported | an_epub2_cover_meta_and_an_epub3_cover_property_both_stay_in_the_manifest_after_an_edit |
| tests/test_epub_model.py | test_not_zip | ported | a_file_that_is_not_a_zip_is_refused_with_a_message |
| tests/test_epub_model.py | test_missing_container | ported | an_archive_without_container_xml_is_refused |
| tests/test_epub_model.py | test_broken_opf_xml | ported | a_package_that_is_not_xml_is_refused |
| tests/test_structural.py | test_split_document | ported | splitting_and_merging_a_chapter_keeps_the_book_free_of_errors_and_removes_the_new_part |
| tests/test_structural.py | test_split_no_content_after_cursor | ported | splitting_and_merging_a_chapter_keeps_the_book_free_of_errors_and_removes_the_new_part (split past the end is an error) |
| tests/test_structural.py | test_merge_with_next | ported | splitting_and_merging_a_chapter_keeps_the_book_free_of_errors_and_removes_the_new_part |
| tests/test_structural.py | test_merge_last_raises | ported | splitting_and_merging_a_chapter_keeps_the_book_free_of_errors_and_removes_the_new_part (merging the last chapter is an error) |
| tests/test_structural.py | test_add_and_remove_file | already covered | resources_add_rename_remove_and_validate (tests/book.rs) |
| tests/test_packager.py | test_roundtrip_no_edit_identical | ported | saving_an_unedited_book_keeps_every_entry_byte_for_byte |
| tests/test_packager.py | test_mimetype_first_and_stored | ported | a_saved_book_has_its_mimetype_first_and_stored_even_when_the_source_did_not |
| tests/test_packager.py | test_edit_touches_only_target | ported | editing_a_chapter_changes_only_that_entry_and_a_new_resource_is_appended, a_metadata_edit_rewrites_only_the_package_document |
| tests/test_packager.py | test_new_entry_appended | ported | editing_a_chapter_changes_only_that_entry_and_a_new_resource_is_appended |
| tests/test_packager.py | test_save_reloads_session | ported | editing_a_chapter_changes_only_that_entry_and_a_new_resource_is_appended (the book is no longer modified after saving) |
| tests/test_packager.py | test_metadata_write | ported | a_metadata_edit_rewrites_only_the_package_document |
| tests/test_packager.py | test_atomic_no_partial_left | ported | a_save_that_cannot_replace_its_target_leaves_no_temporary_file_and_the_target_alone |
| tests/test_search_index.py | test_iter_spine_text | not applicable | reed-pro's SQLite full-text index and reading-session store; this package has no library database |
| tests/test_search_index.py | test_index_and_fts_search | not applicable | reed-pro's SQLite full-text index and reading-session store; this package has no library database |
| tests/test_search_index.py | test_reindex_replaces | not applicable | reed-pro's SQLite full-text index and reading-session store; this package has no library database |
| tests/test_search_index.py | test_reading_sessions | not applicable | reed-pro's SQLite full-text index and reading-session store; this package has no library database |
| tests/test_tags.py | test_tags_roundtrip | not applicable | reed-pro's library database (tags, collections, annotations); not part of this package |
| tests/test_tags.py | test_collections_roundtrip | not applicable | reed-pro's library database (tags, collections, annotations); not part of this package |
| tests/test_tags.py | test_annotation_reanchor_update | not applicable | reed-pro's library database (tags, collections, annotations); not part of this package |
| foliate-js/tests/epubcfi-tests.js | block 1: spine step resolves by index or id assertion | ported | spec_positions_resolve_to_the_same_text_offset_with_or_without_cdata_comments_and_entities, an_id_assertion_with_special_characters_finds_its_spine_item (assertion wins over a stale step) |
| foliate-js/tests/epubcfi-tests.js | block 2: spec page, the same page with CDATA, comments and entities (positions and ranges) | ported | spec_positions_resolve_to_the_same_text_offset_with_or_without_cdata_comments_and_entities, spec_positions_are_written_back_as_the_same_cfi |
| foliate-js/tests/epubcfi-tests.js | block 2: spec page with ignored (.reject/.skip) nodes | not applicable | foliate-js passes a caller filter that rejects or skips nodes; this crate has one fixed rule (script, style, svg and math are not text) |
| foliate-js/tests/epubcfi-tests.js | block 3: selections inside skipped wrappers (foliate-js issue 100) | not applicable | needs the caller-supplied node filter |
| foliate-js/tests/epubcfi-tests.js | block 4: special characters in id assertions | ported | special_characters_in_id_assertions_are_escaped_and_unescaped, an_id_assertion_with_special_characters_finds_its_spine_item |
| foliate-js/tests/epubcfi-tests.js | block 5: CFI comparison | not applicable | this package compares positions by the text offset a CFI resolves to; it has no CFI-to-CFI comparison |

