#!/usr/bin/env python3
"""Write the upstream test inventory: every gridcraft and deckcraft test, with where it went.

    upstream-inventory.py REPO GRIDCRAFT_ROOT DECKCRAFT_ROOT OUT.md

Sources of truth, all in REPO:
  rust/grid-dyn/tests/upstream/ports.report.json, rust/deck-dyn/src/upstream/ports.report.json
      per-test status of the generated ports (tools/port-upstream-tests.py)
  test/fixtures/grid/upstream-formulas.json
      per-test count of function assertions turned into formula cases (tools/extract-formula-cases.py)
  `upstream: PATH::NAME[, NAME...]` comments in hand-written tests (rust/**/tests*, test/*.el)
      the upstream tests a hand-written test ports
  RULES below: the reason a whole upstream file has no adapter-level counterpart
"""

import json
import re
import sys
from collections import Counter, defaultdict
from pathlib import Path

GRID_RULES = [
    (r"^crates/ui-egui/", "gridcraft's egui desktop UI; our UI is the Emacs buffer (see test/office-reader-grid*-test.el)"),
    (r"^apps/", "gridcraft's desktop app and CLI shells, not part of the adapter"),
    (r"^xtask/", "gridcraft's build tooling"),
    (r"^crates/dax/", "DAX / data-model engine; the adapter exposes no data model"),
    (r"^crates/(mcp|sandbox)/", "MCP server and script sandbox; not exposed by the adapter"),
    (r"^crates/pdf/", "PDF export engine; the adapter does not export PDF"),
    (r"^crates/chart/", "chart rasteriser internals; the adapter returns chart SVG text (rust/grid-dyn/tests/grid.rs)"),
    (r"^crates/engine/src/(tests/)?macros|^crates/engine/src/macros/", "macro recorder and VBA-style scripting; not offered in Emacs"),
    (r"python", "Python cells; not offered in Emacs"),
    (r"^crates/engine/src/cmd/(solver|print)/", "Solver add-in and print layout; not offered in Emacs"),
    (r"^crates/xlsx/src/tests/", "reader and writer unit tests on workbooks built in memory; the adapter reaches them through file.open and file.saveAs (see the hand-ported format tests)"),
    (r"^crates/xlsx/", "reader and writer unit tests on workbooks built in memory; the adapter reaches them through file.open and file.saveAs"),
    (r"^crates/(calc|formula|functions|numfmt|math|core|model)/", "engine-internal unit tests of crate APIs the adapter does not expose; their behaviour reaches the grid through the formula and format paths"),
    (r"^crates/engine/", "engine-internal unit test of an API the adapter does not expose"),
]
DECK_RULES = [
    (r"^crates/ui-egui/", "deckcraft's egui desktop UI; our UI is the Emacs buffer (see test/office-reader-deck*-test.el)"),
    (r"^apps/", "deckcraft's desktop app and CLI shells, not part of the adapter"),
    (r"^xtask/", "deckcraft's build tooling"),
    (r"^crates/(mcp)/", "MCP server; not exposed by the adapter"),
    (r"^crates/pdf/", "PDF export engine; the adapter does not export PDF"),
    (r"^crates/render/", "renderer pixel and geometry tests; the adapter's PNG rendering is checked by rust/deck-dyn/src/tests_upstream.rs"),
    (r"^crates/text/", "text layout and shaping internals; reached through slide rendering"),
    (r"^crates/anim/", "animation timeline engine; slides are shown as still images in Emacs"),
    (r"^crates/(media|fonts|geom|color)/", "media decoding, font database and geometry primitives; engine-internal"),
    (r"^crates/(pptx|ppt|format)/", "file-format reader and writer unit tests on models built in memory; the adapter reaches them through file.open and file.saveAs (see the hand-ported round-trip tests)"),
    (r"^crates/model/", "document model unit tests; engine-internal"),
    (r"^crates/engine/", "engine-internal unit test of an API the adapter does not expose"),
]


def enumerate_tests(root):
    """(relative file, line, name) of every #[test] function under root."""
    rows = []
    for path in sorted(Path(root).rglob("*.rs")):
        rel = path.relative_to(root).as_posix()
        if "/target/" in rel or rel.startswith("target/"):
            continue
        pending = False
        for i, line in enumerate(path.read_text(errors="replace").split("\n")):
            if re.match(r"\s*#\[(tokio::)?test", line):
                pending = True
                continue
            m = re.match(r"\s*(?:pub\s+)?(?:async\s+)?fn\s+(\w+)", line)
            if m and pending:
                rows.append((rel, i + 1, m.group(1)))
            if m or (line.strip() and not line.strip().startswith(("#[", "//"))):
                pending = False
    return rows


def hand_markers(repo):
    """{(upstream file, test): [our test, ...]} from `upstream:` comments."""
    found = defaultdict(list)
    files = list((repo / "rust").glob("*/tests/*.rs")) + list((repo / "rust").glob("*/src/tests_upstream.rs")) + list((repo / "test").glob("*.el"))
    for path in files:
        lines = path.read_text().split("\n")
        rel = path.relative_to(repo).as_posix()
        for i, line in enumerate(lines):
            m = re.search(r"upstream:\s*(\S+?)::([\w,\s]+?)\s*$", line)
            if not m or not re.match(r"\s*(//|;;)", line):
                continue
            j = i + 1
            while j < len(lines) and re.search(r"upstream:", lines[j]):
                j += 1
            while j < len(lines) and not re.match(r"\s*(?:#\[test\]|\(ert-deftest|fn |async fn )", lines[j]):
                j += 1
            name = None
            while j < len(lines):
                n = re.match(r"\s*\(ert-deftest\s+(\S+)|\s*(?:async )?fn\s+(\w+)", lines[j])
                if n:
                    name = n.group(1) or n.group(2)
                    break
                j += 1
            for up in re.split(r"[,\s]+", m.group(2)):
                if up:
                    found[(m.group(1), up)].append("%s::%s" % (rel, name))
    return found


def scenario(name):
    return name.replace("_", " ")


def rule_reason(rules, rel):
    for pattern, reason in rules:
        if re.search(pattern, rel):
            return reason
    return "engine-internal unit test"


def one_engine(title, tests, rules, reports, markers, formula_stats, out):
    """Write the sections of one engine; return its counters."""
    by_src = {}
    for module, rep in reports.items():
        by_src.setdefault(rep["src"], []).append((module, rep))
    status = {}
    for rel, line, name in tests:
        key = (rel, name)
        rows = [(m, r["tests"][name]) for m, r in by_src.get(rel, []) if name in r["tests"]]
        if (rel, name) in markers:
            status[key] = ("ported", "hand-written: " + ", ".join(sorted(set(markers[(rel, name)]))))
        elif rows and any(t["status"] == "ported" for _, t in rows):
            module = next(m for m, t in rows if t["status"] == "ported")
            status[key] = ("ported", "generated: `%s` module `%s`" % (reports[module]["out"], module))
        elif rows:
            status[key] = ("not applicable", rows[0][1]["reason"])
        elif (rel, name) in formula_stats and formula_stats[(rel, name)]["extracted"]:
            s = formula_stats[(rel, name)]
            status[key] = ("ported", "formula conformance cases: %d of %d assertions (rust/grid-dyn/tests/upstream_formulas.rs, test/fixtures/grid/upstream-formulas.json)" % (s["extracted"], s["asserts"]))
        else:
            status[key] = ("not applicable", rule_reason(rules, rel))
    ported = sum(1 for s in status.values() if s[0] == "ported")
    out.append("## %s\n" % title)
    out.append("Inventoried %d, ported %d, not applicable %d.\n" % (len(status), ported, len(status) - ported))
    # whole-file not-applicable rows
    files = defaultdict(list)
    for rel, line, name in tests:
        files[rel].append((line, name))
    whole = {}
    detailed = []
    for rel, items in sorted(files.items()):
        sts = [status[(rel, n)] for _, n in items]
        if all(s[0] == "not applicable" for s in sts) and len({s[1] for s in sts}) == 1 and rel not in {r["src"] for r in reports.values()}:
            whole[rel] = (len(items), sts[0][1])
        else:
            detailed.append(rel)
    out.append("### Not applicable, by file\n")
    out.append("| upstream file | tests | reason |\n|---|---:|---|")
    for rel, (n, why) in sorted(whole.items()):
        out.append("| `%s` | %d | %s |" % (rel, n, why))
    out.append("")
    out.append("### Per test\n")
    out.append("Tests of files that were ported or partly ported, one row each: scenario (the test name), upstream file and line, status, and where it went or why not.\n")
    out.append("| scenario | upstream | status | ported as / reason |\n|---|---|---|---|")
    for rel in detailed:
        for line, name in files[rel]:
            st, why = status[(rel, name)]
            out.append("| %s | `%s:%d` | %s | %s |" % (scenario(name), rel, line, st, why.replace("|", "\\|").replace("\n", " ")))
    out.append("")
    return len(status), ported


def main():
    repo = Path(sys.argv[1])
    grid_root, deck_root, out_path = Path(sys.argv[2]).expanduser(), Path(sys.argv[3]).expanduser(), Path(sys.argv[4])
    markers = hand_markers(repo)
    reports = {}
    for key, path, out_dir in (("grid", repo / "rust/grid-dyn/tests/upstream/ports.report.json", "rust/grid-dyn/tests/upstream"),
                               ("deck", repo / "rust/deck-dyn/src/upstream/ports.report.json", "rust/deck-dyn/src/upstream")):
        data = json.loads(path.read_text())
        for module, rep in data.items():
            rep["out"] = "%s/%s.rs" % (out_dir, module)
        reports[key] = data
    known = {(rel, name) for root in (grid_root, deck_root) for rel, _, name in enumerate_tests(root)}
    unknown = sorted(k for k in markers if k not in known)
    if unknown:
        sys.exit("upstream: markers naming no upstream test:\n" + "\n".join("  %s::%s -> %s" % (k + (markers[k],)) for k in unknown))
    cases = json.loads((repo / "test/fixtures/grid/upstream-formulas.json").read_text())
    formula_stats = {(t["file"], t["test"]): t for t in cases["tests"]}
    out = ["# Upstream test port: gridcraft and deckcraft\n",
           "Generated by `tools/upstream-inventory.py`; do not edit.  Upstream: gridcraft rev `2acbe102`, deckcraft rev `463487f0` (MIT OR Apache-2.0).\n"]
    body = []
    g_total, g_ported = one_engine("Spreadsheet engine (gridcraft)", enumerate_tests(grid_root), GRID_RULES, reports["grid"], markers, formula_stats, body)
    d_total, d_ported = one_engine("Presentation engine (deckcraft)", enumerate_tests(deck_root), DECK_RULES, reports["deck"], markers, {}, body)
    out.append("## Summary\n")
    out.append("| engine | inventoried | ported | not applicable |\n|---|---:|---:|---:|")
    out.append("| gridcraft | %d | %d | %d |" % (g_total, g_ported, g_total - g_ported))
    out.append("| deckcraft | %d | %d | %d |" % (d_total, d_ported, d_total - d_ported))
    out.append("| total | %d | %d | %d |\n" % (g_total + d_total, g_ported + d_ported, g_total + d_total - g_ported - d_ported))
    out.extend(body)
    out_path.write_text("\n".join(out) + "\n")
    print("grid %d/%d, deck %d/%d" % (g_ported, g_total, d_ported, d_total))


if __name__ == "__main__":
    main()
