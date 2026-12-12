# PDF fixtures

| File | Origin | Licence |
|------|--------|---------|
| `four-pages.pdf`, `multipage4.pdf`, `layers-templates.pdf`, `korean-hwp-form.pdf` | Written for this project. | GPL-3.0-or-later |
| `korean-chrome.pdf`, `korean-cupsfilter.pdf`, `script-*.pdf` | Produced for this project from Chrome and CUPS output of the sample texts. | GPL-3.0-or-later |
| `openssl-signed.pdf` | `crates/sign/tests/data/openssl-signed.pdf` of pdfcraft (https://github.com/hwiorn/pdfcraft, rev ea4796d), unchanged: a one-page PDF signed by `openssl cms` (`adbe.pkcs7.detached`), a signature pdfcraft did not make. | MIT OR Apache-2.0 |
| `x509-rsa-sha1.pdf` | `crates/sign/tests/data/x509-rsa-sha1.pdf` of pdfcraft, unchanged: the legacy `adbe.x509.rsa_sha1` signature format. | MIT OR Apache-2.0 |

The tests that build their documents in code (`pdf_of`, `pages_pdf` in `rust/pdf-dyn/tests/upstream.rs`,
`orpu-test--pdf` in `test/office-reader-pdf-upstream-test.el`) follow the documents the pdfcraft tests
write; nothing was copied for them. The inventory of the upstream cases is
`docs/plans/2026-12-12-upstream-test-port.md`.
